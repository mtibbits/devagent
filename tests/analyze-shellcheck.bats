#!/usr/bin/env bats
# #55: diff-scoped shellcheck analyzer — findings are NEW iff their line falls
# in a changed hunk range vs baseline (static_analysis_diff.py's filter_novel
# semantics; no baseline shellcheck run, no worktree).
load 'helpers/common'

setup() {
    devagent_test_setup
    export DEVAGENT_DATE_OVERRIDE=1999-01-02   # #338: freeze the analyze date
    # Baseline commit: a script with a PRE-EXISTING warning (SC2164, bare cd)
    # on a line the branch never touches, plus a clean line. (SC2086 is only
    # info-level — below the --severity=warning cutoff — verified live.)
    cat > "$SOURCE_DIR/tool.sh" <<'SH'
#!/usr/bin/env bash
cd /pre-existing
echo "clean line"
SH
    ( cd "$SOURCE_DIR" \
      && git add tool.sh && git commit -q -m baseline )
    BASELINE_SHA="$(cd "$SOURCE_DIR" && git rev-parse HEAD)"
    ( cd "$SOURCE_DIR" && git checkout -q -b fix/1-x )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "fix/1-x"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$BASELINE_SHA"
}
teardown() { devagent_test_teardown; }

run_shellcheck_analyzer() {
    run env \
        HOME="$HOME" \
        DEVAGENT_ROOT="$DEVAGENT_ROOT" \
        bash "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1
}

_artifact() { echo "$DEVDOC_DIR/Issue-1/analysis/${DEVAGENT_DATE_OVERRIDE}-shellcheck.txt"; }

# #657: _shadow_shellcheck_version <rc> <text> — PATH-shadow `shellcheck` so
# `--version` prints <text> (printf %b escapes, so a CR stays an escape in this
# source) with exit <rc>, while every other call execs the REAL binary — the
# findings stay real. Unquoted heredoc (the devagent_stub idiom): $real, the
# fixture path and <rc> are baked in at write time; the runtime references are
# escaped.
_shadow_shellcheck_version() {
    local rc="$1"
    printf '%b' "$2" > "$DEVAGENT_TMP/sc-version.txt"
    local real
    real="$(command -v shellcheck)"
    [ "$real" != "$DEVAGENT_STUB_BIN/shellcheck" ] || return 1
    cat > "$DEVAGENT_STUB_BIN/shellcheck" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then
    cat "$DEVAGENT_TMP/sc-version.txt"
    exit $rc
fi
exec "$real" "\$@"
STUB
    chmod +x "$DEVAGENT_STUB_BIN/shellcheck"
}

@test "new warning on a changed line is reported as NEW (#55)" {
    # Append a new bare cd — a changed (added) line with warning-level SC2164.
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ -f "$(_artifact)" ]
    grep -q 'SC2164' "$(_artifact)"
    grep -qE 'NEW findings: [1-9]' "$(_artifact)"
}

@test "pre-existing warning on an untouched line is NOT new (#55)" {
    # Touch only the clean line; the baseline SC2164 on line 2 is untouched.
    sed -i 's/clean line/clean line v2/' "$SOURCE_DIR/tool.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'NEW findings: 0' "$(_artifact)"
}

@test "no shell files changed: empty scope recorded, exit 0 (#55)" {
    echo "docs" > "$SOURCE_DIR/README.md"
    ( cd "$SOURCE_DIR" && git add README.md )
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'scope: 0 file' "$(_artifact)"
}

@test "file deleted since baseline does not crash the run (#55)" {
    ( cd "$SOURCE_DIR" && git rm -q tool.sh )
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'scope: 0 file' "$(_artifact)"
}

@test "file added since baseline is scoped and scanned (#55)" {
    printf '#!/usr/bin/env bash\ncd /somewhere\n' > "$SOURCE_DIR/new.sh"
    ( cd "$SOURCE_DIR" && git add new.sh )
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'new.sh' "$(_artifact)"
    grep -qE 'NEW findings: [1-9]' "$(_artifact)"
}

@test "trailing pure-deletion hunk does not kill the run (#55 review HIGH)" {
    # Deleting the LAST line makes the file's final hunk `+c,0` — the range
    # loop's tail status must not propagate through set -e.
    sed -i '$d' "$SOURCE_DIR/tool.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'NEW findings: 0' "$(_artifact)"
}

@test "dot-sibling filename does not cross-match findings (#55 review MED)" {
    # a.b.sh is changed with ranges covering line 2; axb.sh's warning sits on
    # its UNtouched line 2. A regex-y `grep ^a.b.sh:` would claim axb.sh:2.
    printf '#!/usr/bin/env bash\ncd /pre\necho ok\n' > "$SOURCE_DIR/axb.sh"
    ( cd "$SOURCE_DIR" && git add axb.sh && git commit -q -m axb )
    BASELINE_SHA="$(cd "$SOURCE_DIR" && git rev-parse HEAD)"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$BASELINE_SHA"
    printf '#!/usr/bin/env bash\necho two\necho three\n' > "$SOURCE_DIR/a.b.sh"
    ( cd "$SOURCE_DIR" && git add a.b.sh )
    printf 'echo touched-tail\n' >> "$SOURCE_DIR/axb.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'NEW findings: 0' "$(_artifact)"
}

@test "an unresolvable baseline dies loud without a vacuous empty-scope pass (#314)" {
    # A bad baseline ref makes `git diff` fail. The pre-#314 code ran that diff
    # inside a process substitution whose non-zero exit was invisible → files=()
    # → the "empty scope" branch → exit 0: a VACUOUS pass that let analyze.sh
    # mark step 11 [x] with zero analysis. It must die loud instead.
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "no-such-baseline-ref-314"
    run_shellcheck_analyzer
    [ "$status" -ne 0 ]
    # A die-only fragment: "baseline:" also prints on the empty-scope artifact,
    # so pin the failure path with a phrase that never appears on a pass (#314 review).
    [[ "$output" == *"unresolvable"* ]]
    [[ "$output" == *"no-such-baseline-ref-314"* ]]   # names the offending baseline
    [ ! -f "$(_artifact)" ]                # no success artifact was written
}

@test "missing shellcheck binary dies loud without a success artifact (#55)" {
    stub="$DEVAGENT_TMP/no-shellcheck-path"
    mkdir -p "$stub"
    for t in bash git sed grep sort wc date mkdir tee cat env dirname python3 awk cut tr head tail uname; do
        p="$(command -v "$t" 2>/dev/null || true)"
        [ -n "$p" ] && ln -s "$p" "$stub/$t"
    done
    run env PATH="$stub" \
        HOME="$HOME" \
        DEVAGENT_ROOT="$DEVAGENT_ROOT" \
        bash "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"shellcheck"* ]]
    [ ! -f "$(_artifact)" ]
}

@test "untracked shell file is scoped with a whole-file range and its finding is NEW (#591)" {
    # The TRACKED sibling of this test is "file added since baseline is scoped and
    # scanned (#55)", which `git add`s the file. This one does NOT: an untracked
    # *.sh produced no diff hunks at all, so it never entered scope and every
    # warning in it counted as pre-existing. The SC2164 sits on line 3 — an
    # INTERIOR line, so a line-1-only range cannot pass this.
    printf '#!/usr/bin/env bash\necho one\ncd /untracked-new\n' > "$SOURCE_DIR/fresh.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'fresh.sh' "$(_artifact)"
    grep -q 'fresh.sh:3' "$(_artifact)"
    grep -qE 'NEW findings: [1-9]' "$(_artifact)"
}

@test "a gitignored untracked shell file is NOT scoped (#591)" {
    printf 'skipme.sh\n' > "$SOURCE_DIR/.gitignore"
    ( cd "$SOURCE_DIR" && git add .gitignore && git commit -q -m gitignore )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" \
        baseline_sha "$(cd "$SOURCE_DIR" && git rev-parse HEAD)"
    printf '#!/usr/bin/env bash\ncd /ignored\n' > "$SOURCE_DIR/skipme.sh"
    printf '#!/usr/bin/env bash\ncd /seen\n' > "$SOURCE_DIR/seen.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    # POSITIVE CONTROL: the sweep DID run, so skipme.sh's absence is an exclusion
    # rather than an empty enumeration (register: Issue-337).
    grep -q 'seen.sh' "$(_artifact)"
    # Precise no-match (rc 1), never `-ne 0`: grep's rc 2 ("could not open the
    # artifact") satisfies `-ne 0` vacuously (register: Issue-337).
    run grep -c 'skipme\.sh' "$(_artifact)"
    [ "$status" -eq 1 ]
}

@test "a TRACKED file with only pure-deletion hunks gets no whole-file range (#591)" {
    # #591's whole-file range is keyed on UNTRACKEDNESS, never on "this file has
    # no hunks". tool.sh's baseline SC2164 is on line 2; a 1..N range for a
    # deletion-only diff would report that pre-existing finding as NEW. The #55
    # "trailing pure-deletion hunk" test shares this property incidentally — this
    # one NAMES it, so a regression reddens with its reason attached.
    sed -i '$d' "$SOURCE_DIR/tool.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'tool.sh' "$(_artifact)"          # it IS in scope
    grep -q 'NEW findings: 0' "$(_artifact)"  # but carries no range
}

@test "an untracked shell file with a non-ASCII name is scoped, not silently dropped (#591)" {
    # ls-files QUOTES such a name by default ("caf\303\251.sh" — measured on git
    # 2.55); the quoted form fails the -f test and vanishes, the silent direction
    # this issue removes (improve bug 2). The finding sits on line 2 of each file.
    printf '#!/usr/bin/env bash\ncd /accent\n' > "$SOURCE_DIR/café.sh"
    printf '#!/usr/bin/env bash\ncd /plain\n' > "$SOURCE_DIR/plain.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'plain.sh:2' "$(_artifact)"   # positive control
    grep -q 'café.sh:2' "$(_artifact)"
}

@test "a TRACKED shell file with a non-ASCII name is scoped, not silently dropped (#591)" {
    # redmr 2026-09-06 MINOR: core.quotePath=false was applied to the untracked
    # enumeration only. `git diff --name-only` QUOTES the same name
    # ("caf\303\251.sh") by default, so a TRACKED café.sh failed the -f test and
    # vanished from scope — the identical silent direction, one call up. Both
    # files are committed since baseline (tracked, never untracked); plain.sh is
    # the positive control. The finding sits on line 2 of each.
    printf '#!/usr/bin/env bash\ncd /accent\n' > "$SOURCE_DIR/café.sh"
    printf '#!/usr/bin/env bash\ncd /plain\n' > "$SOURCE_DIR/plain.sh"
    ( cd "$SOURCE_DIR" && git add café.sh plain.sh && git commit -q -m "add both" )
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'plain.sh:2' "$(_artifact)"   # positive control
    grep -q 'café.sh:2' "$(_artifact)"
}

@test "the artifact header names each untracked file on one exact line (#591)" {
    # The shell family's artifact-visible notice — the twin of the python
    # `Untracked files (whole-file scope):` line. Anchored both ends: no trailing
    # space, nothing else on the line.
    printf '#!/usr/bin/env bash\necho ok\n' > "$SOURCE_DIR/fresh.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q '^untracked (whole-file scope): fresh.sh$' "$(_artifact)"
}

@test "the artifact header stamps the analyzer version on one exact line (#657)" {
    _shadow_shellcheck_version 0 \
        'ShellCheck - shell script analysis tool\nversion: 9.9.9-stub\nlicense: GNU General Public License, version 3\n'
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ "$(grep -c '^analyzer:' "$(_artifact)")" -eq 1 ]
    grep -qx 'analyzer: shellcheck 9.9.9-stub' "$(_artifact)"
    # Placement is RELATIVE (never an absolute line number): a header data line,
    # ahead of the variable-length scope list.
    local analyzer_ln scope_ln
    analyzer_ln="$(grep -n '^analyzer:' "$(_artifact)" | cut -d: -f1)"
    scope_ln="$(grep -n '^scope:' "$(_artifact)" | cut -d: -f1)"
    [ "$analyzer_ln" -lt "$scope_ln" ]
    # DELEGATION CONTROL: the shadow handed the findings run to the real binary —
    # one that answered every call with the canned text finds nothing.
    grep -q 'SC2164' "$(_artifact)"
    grep -qE 'NEW findings: [1-9]' "$(_artifact)"
}

@test "a CRLF --version stamps the version without a carriage return (#657)" {
    # A Windows shellcheck build prints CRLF; the stamp must not carry the CR.
    _shadow_shellcheck_version 0 \
        'ShellCheck - shell script analysis tool\r\nversion: 9.9.9-stub\r\nlicense: x\r\n'
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'analyzer: shellcheck 9.9.9-stub' "$(_artifact)"
    # Precise no-match (rc 1), never `-ne 0` (register: Issue-337).
    run grep -c $'\r' "$(_artifact)"
    [ "$status" -eq 1 ]
}

@test "an unreadable --version stamps (version unknown) and analysis still runs (#657)" {
    # No `version:` line AND a failing exit: neither may stop step 13 (no runtime
    # version gate), and the degraded reading is spelled out, never left empty.
    _shadow_shellcheck_version 2 'garbage\n'
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'analyzer: shellcheck (version unknown)' "$(_artifact)"
    grep -qE 'NEW findings: [1-9]' "$(_artifact)"   # analysis ran to the end
}

@test "the real shellcheck --version stamps a dotted version (#657)" {
    # No shadow: the ONE permitted shape, against whatever shellcheck is installed —
    # an upstream `--version` format change reddens here, never at runtime.
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'scope: 0 file' "$(_artifact)"   # path control: the empty-scope exit carries it too
    grep -qE '^analyzer: shellcheck [0-9]+\.[0-9]+\.[0-9]+$' "$(_artifact)"
}

@test "the analyzer header records its version policy (#657 AC2)" {
    # The header region only — a mention elsewhere in the file cannot satisfy it.
    local hdr
    hdr="$(sed -n '1,/^set -euo pipefail$/p' "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh")"
    grep -q '^# Analyzer version (#657):' <<<"$hdr"
    grep -q 'no runtime version gate' <<<"$hdr"
    grep -q 'CONTRIBUTING.md' <<<"$hdr"
}

@test "a relative PATH entry still scans with the stamped binary after the cd (#657)" {
    # `command -v` answers a relative PATH entry with a relative path, and the
    # findings run cds into source_dir before it execs: unanchored, nothing runs
    # there and, since #675, the scan fails loud with exit=127 (pre-#675 it
    # stamped a vacuous NEW findings: 0; redmr, 2026-10-02).
    local rel="$DEVAGENT_TMP/relpath"
    mkdir -p "$rel/bin"
    ln -s "$(command -v shellcheck)" "$rel/bin/shellcheck"
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    # shellcheck disable=SC2016  # $1 is bash -c's own positional, expanded there
    run bash -c 'cd "$1" && shift && exec env "$@"' _ "$rel" \
        PATH="bin:$PATH" \
        HOME="$HOME" \
        DEVAGENT_ROOT="$DEVAGENT_ROOT" \
        bash "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qE '^analyzer: shellcheck [^(]' "$(_artifact)"   # a version was stamped
    grep -q 'SC2164' "$(_artifact)"
    grep -qE 'NEW findings: [1-9]' "$(_artifact)"
}

# ---- #675: the scan's exit status is classified, never swallowed ----

# A failed scan writes NO count line. It uses `run`, so it clobbers
# $status/$output: call it LAST, after every analyzer assertion.
_no_count_lines() {
    run grep -cE '^(total findings in scoped files|NEW findings):' "$(_artifact)"
    [ "$status" -eq 1 ]
}

@test "a scoped file vanishing before the scan fails loud: exit=2, no count lines (#675)" {
    # The shadow deletes the scoped untracked new.sh on the findings call, then
    # execs the REAL binary: shellcheck reports tool.sh's finding and exits 2 on
    # the missing file. Pass-through shadow, inline until #681's helper lands.
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    printf '#!/usr/bin/env bash\ncd /gone\n' > "$SOURCE_DIR/new.sh"
    local real
    real="$(command -v shellcheck)"
    [ "$real" != "$DEVAGENT_STUB_BIN/shellcheck" ]
    cat > "$DEVAGENT_STUB_BIN/shellcheck" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" != "--version" ]; then
    rm -f "$SOURCE_DIR/new.sh"
fi
exec "$real" "\$@"
STUB
    chmod +x "$DEVAGENT_STUB_BIN/shellcheck"
    run_shellcheck_analyzer
    [ "$status" -eq 1 ]
    # Die-only fragment: the echoed artifact alone carries a bare `exit=2`.
    [[ "$output" == *"scan FAILED (exit=2)"* ]]
    [[ "$output" == *"$(_artifact)"* ]]
    grep -qx 'shellcheck: exit=2' "$(_artifact)"
    grep -qE '^tool\.sh:4:.*SC2164' "$(_artifact)"   # stdout kept verbatim
    grep -q 'openBinaryFile' "$(_artifact)"          # stderr kept verbatim
    _no_count_lines
}

@test "an exec failure after a good --version fails loud: exit=127, real version stamped (#675)" {
    # The shadow answers --version through the real binary, deleting itself
    # first: the findings call then finds no binary at the stamped path.
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    local real
    real="$(command -v shellcheck)"
    [ "$real" != "$DEVAGENT_STUB_BIN/shellcheck" ]
    cat > "$DEVAGENT_STUB_BIN/shellcheck" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then
    rm -f "\$0"
    exec "$real" --version
fi
exec "$real" "\$@"
STUB
    chmod +x "$DEVAGENT_STUB_BIN/shellcheck"
    run_shellcheck_analyzer
    [ "$status" -eq 1 ]
    [[ "$output" == *"scan FAILED (exit=127)"* ]]
    grep -qx 'shellcheck: exit=127' "$(_artifact)"
    grep -qE '^analyzer: shellcheck [0-9]+\.[0-9]+\.[0-9]+$' "$(_artifact)"
    _no_count_lines
}

@test "an option-shaped untracked name (-x.sh) is scanned after -- (#675)" {
    # Counts first: without `--` the name is parsed as options, so the red
    # comes from the missing `--`, not only from the missing exit line.
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    printf '#!/usr/bin/env bash\ncd /x\n' > "$SOURCE_DIR/-x.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'total findings in scoped files: 3' "$(_artifact)"
    grep -q '^NEW findings: 2 ' "$(_artifact)"
    grep -qx 'shellcheck: exit=1' "$(_artifact)"
}

@test "a clean scope records shellcheck: exit=0 between the header and the counts (#675)" {
    printf '#!/usr/bin/env bash\necho ok\n' > "$SOURCE_DIR/fresh.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ "$(grep -c '^shellcheck: ' "$(_artifact)")" -eq 1 ]
    grep -qx 'shellcheck: exit=0' "$(_artifact)"
    grep -q '^NEW findings: 0 ' "$(_artifact)"
    # Placement is RELATIVE (never an absolute line number).
    local untracked_ln exit_ln total_ln
    untracked_ln="$(grep -n '^untracked (whole-file scope):' "$(_artifact)" | cut -d: -f1)"
    exit_ln="$(grep -n '^shellcheck: ' "$(_artifact)" | cut -d: -f1)"
    total_ln="$(grep -n '^total findings in scoped files:' "$(_artifact)" | cut -d: -f1)"
    [ "$untracked_ln" -lt "$exit_ln" ]
    [ "$exit_ln" -lt "$total_ln" ]
}

@test "an -o-shaped name (-ofoo.sh) is scanned, not consumed as -o's argument (#675)" {
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    printf '#!/usr/bin/env bash\ncd /o\n' > "$SOURCE_DIR/-ofoo.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q '^NEW findings: 2 ' "$(_artifact)"
    grep -qx 'shellcheck: exit=1' "$(_artifact)"
}

@test "a --rcfile=-shaped name cannot turn a scoped file into the rcfile (#675)" {
    # Unprotected, `--rcfile=rc.sh` loads rc.sh's `disable=all` and hides
    # tool.sh's new finding.
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    printf '#!/usr/bin/env bash\ncd /hidden\n' > "$SOURCE_DIR/--rcfile=rc.sh"
    printf 'disable=all\n' > "$SOURCE_DIR/rc.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q '^tool\.sh:4:.*SC2164' "$(_artifact)"
    grep -qx 'shellcheck: exit=1' "$(_artifact)"
}

@test "a cd into the measured tree that fails after scoping writes not run and dies (#675)" {
    # git dies first on an unreachable tree, so the scan's own cd is reached only by
    # moving the tree (here source_dir) away after the last git call
    # before the scan (ls-files). The shim keeps the real git's rc.
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    local real_git
    real_git="$(command -v git)"
    [ "$real_git" != "$DEVAGENT_STUB_BIN/git" ]
    cat > "$DEVAGENT_STUB_BIN/git" <<STUB
#!/usr/bin/env bash
"$real_git" "\$@"
rc=\$?
case " \$* " in
    *" ls-files "*)
        if [ -d "$SOURCE_DIR" ]; then mv "$SOURCE_DIR" "$SOURCE_DIR.gone"; fi ;;
esac
exit \$rc
STUB
    chmod +x "$DEVAGENT_STUB_BIN/git"
    run_shellcheck_analyzer
    [ "$status" -eq 1 ]
    [[ "$output" == *"scan not run: cd into '$SOURCE_DIR' failed"* ]]
    grep -qx 'shellcheck: not run (cd into the measured tree failed)' "$(_artifact)"
    run grep -c '^shellcheck: exit=' "$(_artifact)"
    [ "$status" -eq 1 ]
    _no_count_lines
}

@test "the empty-scope path runs no scan and writes no shellcheck: line (#675)" {
    # Green before #675 by design: pins that the exit line stays below the
    # empty-scope exit.
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q 'NEW findings: 0 (empty scope)' "$(_artifact)"
    run grep -c '^shellcheck: ' "$(_artifact)"
    [ "$status" -eq 1 ]
}

@test "the analyzer header states the failure split and gives #117 no ownership (#675)" {
    local script="$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh"
    local hdr
    hdr="$(sed -n '1,/^set -euo pipefail$/p' "$script")"
    grep -q 'fails step 13 loud' <<<"$hdr"
    grep -qi 'report-not-fail' <<<"$hdr"
    run grep -c "#117's remit" "$script"
    [ "$status" -eq 1 ]
    run grep -c '#117 owns' "$script"
    [ "$status" -eq 1 ]
    grep -q 'the #117 class' "$script"   # positive control: the scan saw the file
    grep -qF 'shellcheck: exit=<rc>' "$DEVAGENT_ROOT/commands/analyze.md"
}

# ---- #692: every death after the header is marked in the artifact, then named ----

# _shim_git_u0: a PATH git that dies (128) on the -U0 hunk read, the real git otherwise.
_shim_git_u0() {
    local real_git
    real_git="$(command -v git)"
    [ "$real_git" != "$DEVAGENT_STUB_BIN/git" ] || return 1
    cat > "$DEVAGENT_STUB_BIN/git" <<STUB
#!/usr/bin/env bash
case " \$* " in *" -U0 "*) echo "fatal: shim" >&2; exit 128 ;; esac
exec "$real_git" "\$@"
STUB
    chmod +x "$DEVAGENT_STUB_BIN/git"
}

@test "a git diff -U0 failure after the scan leaves a stage marker and names the artifact (#692)" {
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    _shim_git_u0
    run_shellcheck_analyzer
    [ "$status" -ne 0 ]
    [[ "$output" == *"ABORTED at 'git diff -U0'"* ]]
    [[ "$output" == *"$(_artifact)"* ]]
    grep -qx 'shellcheck: exit=1' "$(_artifact)"
    [ "$(tail -n 1 "$(_artifact)")" = 'shellcheck: aborted (git diff -U0)' ]
    _no_count_lines
}

@test "a mktemp failure leaves a marked, named artifact (#692)" {
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    devagent_stub mktemp "" 1
    run_shellcheck_analyzer
    [ "$status" -ne 0 ]
    [[ "$output" == *"ABORTED at 'mktemp'"* ]]
    [[ "$output" == *"$(_artifact)"* ]]
    grep -qx 'shellcheck: aborted (mktemp)' "$(_artifact)"
    _no_count_lines
}

@test "a counts write cut inside a line still leaves the marker on its own line (#692)" {
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    # A short write, as on a full disk: part of the counts, then a failure.
    printf() {
        case "${2-}" in 'total findings'*) builtin printf '%s' "${2:0:150}"; return 1 ;; esac
        builtin printf "$@"
    }
    export -f printf
    run_shellcheck_analyzer
    unset -f printf
    [ "$status" -ne 0 ]
    [[ "$output" == *"ABORTED at 'count lines'"* ]]
    grep -q '^NEW findings: 1 ' "$(_artifact)"
    [ "$(tail -n 1 "$(_artifact)")" = 'shellcheck: aborted (count lines)' ]
}

@test "a TERM during the scan leaves a marked artifact (#692)" {
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    local pidf="$DEVAGENT_TMP/scan.pid" an rc=0
    # The scan call records its own pid and becomes a sleep; --version answers at once.
    cat > "$DEVAGENT_STUB_BIN/shellcheck" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then echo "version: 9.9.9"; exit 0; fi
echo "\$\$" > "$pidf.tmp"; mv "$pidf.tmp" "$pidf"
exec sleep 60
STUB
    chmod +x "$DEVAGENT_STUB_BIN/shellcheck"
    bash "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1 \
        > "$DEVAGENT_TMP/an.log" 2>&1 3>&- &
    an=$!
    for _ in $(seq 1 200); do [ ! -s "$pidf" ] || break; sleep 0.1; done
    [ -s "$pidf" ] || { kill "$an"; cat "$DEVAGENT_TMP/an.log"; return 1; }
    kill -TERM "$an"
    wait "$an" || rc=$?
    kill "$(cat "$pidf")" 2>/dev/null || true
    [ "$rc" -ne 0 ]
    [ "$(grep -c '^shellcheck: aborted (scan)$' "$(_artifact)")" -eq 1 ]
    [ "$(grep -c '^shellcheck: ' "$(_artifact)")" -eq 1 ]
    _no_count_lines
}

@test "a classified failure is marked once (#692)" {
    # Green before #692 by design: a guard on the EXIT trap.
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    SHELLCHECK_OPTS=--bogus run_shellcheck_analyzer
    [ "$status" -eq 1 ]
    [[ "$output" == *"scan FAILED (exit=3)"* ]]
    [[ "$output" != *"ABORTED"* ]]
    [ "$(grep -c '^shellcheck: ' "$(_artifact)")" -eq 1 ]
}

@test "a finished scan whose output cannot be printed still succeeds (#692)" {
    [ -c /dev/full ] || skip "no /dev/full here"
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    local rc=0
    bash "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1 \
        > /dev/full 2> "$DEVAGENT_TMP/err" || rc=$?
    [ "$rc" -eq 0 ] || { cat "$DEVAGENT_TMP/err"; return 1; }
    grep -q '^NEW findings: 1 ' "$(_artifact)"
    run grep -c 'aborted' "$(_artifact)"
    [ "$status" -eq 1 ]
}

@test "the scan's temp file is removed on success and on an aborted scan (#692)" {
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    export TMPDIR="$DEVAGENT_TMP/private-tmp"
    mkdir -p "$TMPDIR"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ -z "$(ls -A "$TMPDIR")" ]
    _shim_git_u0
    run_shellcheck_analyzer
    [ "$status" -ne 0 ]
    [[ "$output" == *"ABORTED"* ]]
    [ -z "$(ls -A "$TMPDIR")" ]
}

@test "an empty scope run prints no trap noise (#692)" {
    # Green before #692 by design: the trap runs before mktemp has set its variable.
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'NEW findings: 0 (empty scope)' "$(_artifact)"
    [[ "$output" != *"unbound variable"* ]]
    [[ "$output" != *"ABORTED"* ]]
}

# --- the measured tree and its stamp (#689) ------------------------------------------

# _stamp_value <key>: the value of the artifact's one <key>: line, which must stand
# before scope:, where neither a scoped name nor a finding can reach it.
_stamp_value() {
    local hdr
    hdr="$(sed '/^scope:/q' "$(_artifact)")"
    [ "$(grep -c "^$1: " "$(_artifact)")" -eq 1 ] || { echo "not one $1: line" >&2; return 1; }
    grep "^$1: " <<<"$hdr" | sed "s/^$1: //"
}

@test "analyzes the recorded worktree_path, not source_dir (#689)" {
    devagent_worktree_issue Issue-1 fix/1-x
    printf 'cd /brand-new\n' >> "$WT/tool.sh"
    printf '#!/usr/bin/env bash\ncd /untracked\n' > "$WT/new.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'scope: 2 file(s)' "$(_artifact)"
    grep -qx '  tool.sh' "$(_artifact)"
    grep -qx '  new.sh' "$(_artifact)"
    grep -q '^NEW findings: 2 ' "$(_artifact)"
    [ "$(_stamp_value tree)" = "$(cd "$WT" && pwd -P)" ]
}

@test "the header carries head:, tree: and branch: before scope: (#689)" {
    local head tree leg
    head="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    tree="$(cd "$SOURCE_DIR" && pwd -P)"
    for leg in empty-scope failed-scan; do
        echo "leg: $leg"
        if [ "$leg" = failed-scan ]; then
            printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
            printf '%s\n' '#!/usr/bin/env bash' \
                '[ "${1:-}" != --version ] || { echo "version: 9.9.9"; exit 0; }' \
                'echo "branch: from-stderr" >&2; exit 3' > "$DEVAGENT_STUB_BIN/shellcheck"
            chmod +x "$DEVAGENT_STUB_BIN/shellcheck"
        fi
        run_shellcheck_analyzer
        if [ "$leg" = empty-scope ]; then
            [ "$status" -eq 0 ]
            [ "$(_stamp_value head)" = "$head  dirty: no" ]
            [ "$(_stamp_value branch)" = "fix/1-x" ]
        else
            [ "$status" -eq 1 ]
            grep -qx 'shellcheck: exit=3' "$(_artifact)"
            [ "$(_stamp_value head)" = "$head  dirty: yes" ]
            sed '/^scope:/q' "$(_artifact)" | grep -qx 'branch: fix/1-x'
        fi
        [ "$(_stamp_value tree)" = "$tree" ]
    done
}

@test "a detached HEAD is stamped branch: (detached) (#689)" {
    git -C "$SOURCE_DIR" checkout -q --detach
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ "$(_stamp_value branch)" = "(detached)" ]
}

@test "a dead recorded worktree_path dies and writes no artifact (#689)" {
    devagent_worktree_issue Issue-1 fix/1-x
    rm -rf "$WT"
    run_shellcheck_analyzer
    [ "$status" -ne 0 ]
    [[ "$output" == *"recorded worktree_path is not a usable git tree"* ]]
    [ ! -e "$(_artifact)" ]
}

@test "an unrecorded linked worktree refuses with TREE MISMATCH and writes no artifact (#689)" {
    local state="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    unset DEVAGENT_TREE_GUARD_OVERRIDE
    devagent_worktree_issue Issue-1 fix/1-x
    devagent_state_set "$state" context.Issue-1.worktree_path ""
    devagent_state_set "$state" worktree_path ""
    cd "$WT"
    run_shellcheck_analyzer
    [ "$status" -ne 0 ]
    [[ "$output" == *"TREE MISMATCH"* ]]
    [ ! -e "$(_artifact)" ]
    export DEVAGENT_TREE_GUARD_OVERRIDE=1
    run_shellcheck_analyzer
    cd /
    [ "$status" -eq 0 ]
    [ "$(_stamp_value tree)" = "$(cd "$SOURCE_DIR" && pwd -P)" ]
}

@test "a tree git cannot describe dies and writes no artifact (#689)" {
    git -C "$SOURCE_DIR" update-ref refs/remotes/origin/x HEAD
    git -C "$SOURCE_DIR" symbolic-ref HEAD refs/remotes/origin/x
    run_shellcheck_analyzer
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot name the tree to analyze, '$SOURCE_DIR': git could not say which branch it is on"* ]]
    [ ! -e "$(_artifact)" ]
}

# ---- #695: findings are read whatever the locale or the name, or the scan has failed ----

E_ACUTE=$'\xc3\xa9'    # the UTF-8 bytes; test names stay ASCII (#565)

# _sh_file <name> <body>: an untracked bash file, or a skip where the filesystem
# refuses the name.
_sh_file() {
    { printf '#!/usr/bin/env bash\n%b' "$2" > "$SOURCE_DIR/$1"; } 2>/dev/null \
        && [ -f "$SOURCE_DIR/$1" ] || skip "this filesystem refuses the name"
}
_commit_all() { ( cd "$SOURCE_DIR" && git add -A && git commit -q -m "add files" ); }
# _rebaseline: commit everything and make that the baseline.
_rebaseline() {
    _commit_all
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" \
        baseline_sha "$(cd "$SOURCE_DIR" && git rev-parse HEAD)"
}

# _stub_shellcheck: PATH-shadow shellcheck with the body on stdin. --version goes to
# the real binary, which the body reaches as "$REAL".
_stub_shellcheck() {
    local real
    real="$(command -v shellcheck)"
    [ "$real" != "$DEVAGENT_STUB_BIN/shellcheck" ] || return 1
    {
        printf '#!/usr/bin/env bash\nREAL=%q\n' "$real"
        printf '[ "${1:-}" != --version ] || exec "$REAL" "$@"\n'
        cat
    } > "$DEVAGENT_STUB_BIN/shellcheck"
    chmod +x "$DEVAGENT_STUB_BIN/shellcheck"
}

# _new_lines: the finding lines under `NEW findings:`, sorted.
_new_lines() { sed -n '/^NEW findings:/,/^-- review/{//!p;}' "$(_artifact)" | LC_ALL=C sort; }

# _first_status: the line the preship reader takes as the scan's status (#692).
_first_status() { grep -m1 '^shellcheck: ' "$(_artifact)"; }

@test "LC_ALL=C: findings in and after a non-ASCII name are all NEW (#695)" {
    mkdir "$SOURCE_DIR/a"
    _sh_file "a/caf$E_ACUTE.sh" 'cd /accent\n'
    _sh_file b.sh 'cd /plain\n'
    _commit_all
    LC_ALL=C LANG=C run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'total findings in scoped files: 2' "$(_artifact)"
    grep -q '^NEW findings: 2 ' "$(_artifact)"
    grep -qF "a/caf$E_ACUTE.sh:2:1: warning: " "$(_artifact)"
    grep -q '^b\.sh:2:1: warning: ' "$(_artifact)"
}

@test "a name that is not valid UTF-8 keeps its findings (#695)" {
    _sh_file $'caf\xe9.sh' 'cd /latin\n'
    _sh_file z.sh 'cd /plain\n'
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -aq '^NEW findings: 2 ' "$(_artifact)"
    LC_ALL=C grep -aqF $'caf\xe9.sh:2:1: warning: ' "$(_artifact)"
}

@test "an unencodable name with no finding does not fail the scan (#695)" {
    # Green before #695 by design: a guard on the new failure.
    _sh_file $'\xc3\xb8-clean.sh' 'echo ok\n'
    _sh_file z.sh 'cd /plain\n'
    LC_ALL=C LANG=C run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q '^NEW findings: 1 ' "$(_artifact)"
}

@test "a shellcheck that re-encodes its gcc output does not hide a finding (#695)" {
    # The Windows binary under a non-UTF-8 console, as measured there: -f gcc goes
    # through the code page with CRLF line ends. Two pages, so no fixed decode passes.
    _sh_file "caf$E_ACUTE.sh" 'cd /accent\n'
    _commit_all
    _stub_shellcheck <<'STUB'
case " $* " in *" -f gcc "*) ;; *) exec "$REAL" "$@" ;; esac
LC_ALL=C.UTF-8 "$REAL" "$@" | iconv -f UTF-8 -t "$SC_CP" | sed 's/$/\r/'
exit "${PIPESTATUS[0]}"
STUB
    local cp
    for cp in CP437 CP850; do
        # Control: the stub does re-encode, so a pass below is not an idle stub.
        ( cd "$SOURCE_DIR" && SC_CP="$cp" shellcheck -f gcc -- "caf$E_ACUTE.sh" ) \
            > "$DEVAGENT_TMP/gcc.out" || true
        LC_ALL=C grep -aqF $'caf\x82.sh:2:1:' "$DEVAGENT_TMP/gcc.out"
        LC_ALL=C grep -aq $'\r$' "$DEVAGENT_TMP/gcc.out"
        SC_CP="$cp" run_shellcheck_analyzer
        [ "$status" -eq 0 ]
        grep -q '^NEW findings: 1 ' "$(_artifact)"
    done
}

@test "a host without C.UTF-8 still attributes every name (#695)" {
    _sh_file "caf$E_ACUTE.sh" 'cd /accent\n'
    _sh_file $'l\xe9.sh' 'cd /latin\n'
    _sh_file z.sh 'cd /plain\n'
    _stub_shellcheck <<'STUB'
LC_ALL=C exec "$REAL" "$@"
STUB
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -aq '^NEW findings: 3 ' "$(_artifact)"
}

@test "a sourced non-ASCII file is followed under LC_ALL=C (#695)" {
    . "$DEVAGENT_ROOT/scripts/lib/utf8-locale.sh"
    utf8_locale_resolve C.UTF-8 en_US.UTF-8 || skip "no UTF-8 locale the analyzer could pick"
    _sh_file "caf$E_ACUTE.sh" 'export greeting=hi\n'
    _sh_file main.sh ". ./caf$E_ACUTE.sh\necho \"\$greeting\"\n"
    LC_ALL=C LANG=C run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q '^scope: 2 file' "$(_artifact)"
    grep -q '^NEW findings: 0 ' "$(_artifact)"
}

@test "an inherited UTF-8 locale reaches shellcheck when C.UTF-8 is missing (#695)" {
    # Green before #695 by design: a pin that always overrode the locale would lose this.
    . "$DEVAGENT_ROOT/scripts/lib/utf8-locale.sh"
    utf8_locale_resolve en_US.UTF-8 || skip "no second UTF-8 locale here"
    _sh_file "caf$E_ACUTE.sh" 'export greeting=hi\n'
    _sh_file main.sh ". ./caf$E_ACUTE.sh\necho \"\$greeting\"\n"
    _stub_shellcheck <<'STUB'
[ "${LC_ALL:-}" != C.UTF-8 ] || export LC_ALL=C
exec "$REAL" "$@"
STUB
    LC_ALL="$UTF8_LOCALE" run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q '^NEW findings: 0 ' "$(_artifact)"
}

@test "with no UTF-8 locale at all shellcheck gets C, not the host's locale (#695)" {
    # In a latin-1 locale shellcheck writes a name's bytes as other characters, which
    # nothing can undo; in C they survive. The env stub fails every probe of the helper.
    printf '#!/bin/sh\ncase "$1" in LC_ALL=*) exit 1 ;; esac\nexec /usr/bin/env "$@"\n' \
        > "$DEVAGENT_STUB_BIN/env"
    chmod +x "$DEVAGENT_STUB_BIN/env"
    _sh_file "caf$E_ACUTE.sh" 'cd /accent\n'
    _stub_shellcheck <<'STUB'
printf '%s\n' "${LC_ALL-unset}" > "$DEVAGENT_TMP/scan.locale"
exec "$REAL" "$@"
STUB
    export DEVAGENT_TMP
    LC_ALL=en_US.ISO-8859-1 run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ "$(cat "$DEVAGENT_TMP/scan.locale")" = C ]
    grep -q '^NEW findings: 1 ' "$(_artifact)"
}

@test "finding lines equal shellcheck's own gcc lines (#695)" {
    # Green before #695 by design: the line shape is pinned against the tool itself.
    # five.sh has no final newline: its error is placed just past the end of a line.
    _sh_file one.sh '\t\tcd /tabs\n \t cd /x; cd /y\nx="é\t"; cd /z\t\n'
    _sh_file two.sh 'cd /a\r\n\tfor f in $(ls); do cd "$f"; done\n'
    _sh_file three.sh 'if true; then\n\tcd /open\n'
    _sh_file four.sh 'x="\xc3\xa9\xe9\t"; cd "$x"\n'     # a byte that is not UTF-8
    _sh_file five.sh 'foo() {\n\tcd /x'
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    ( cd "$SOURCE_DIR" && LC_ALL=C.UTF-8 shellcheck --severity=warning -f gcc -- one.sh two.sh three.sh four.sh five.sh ) \
        | LC_ALL=C sort > "$DEVAGENT_TMP/gcc.lines" || true
    grep -q ': error: ' "$DEVAGENT_TMP/gcc.lines"
    [ "$(wc -l < "$DEVAGENT_TMP/gcc.lines")" -ge 6 ]
    diff "$DEVAGENT_TMP/gcc.lines" <(_new_lines)
}

@test "files that source each other are scanned in one call (#695)" {
    # Green before #695 by design. shellcheck follows a source only into files of the
    # same call: scanned one by one, main.sh would gain a false SC2154 and SC2034.
    _sh_file lib.sh 'from_lib=1\necho "$from_main"\n'
    _sh_file main.sh 'from_main=1\n. ./lib.sh\necho "$from_lib"\n'
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    run grep -c '^main\.sh:' "$(_artifact)"
    [ "$status" -eq 1 ]
    grep -q '^NEW findings: 2 ' "$(_artifact)"
}

@test "output cut off with exit 1 is a failed scan (#695)" {
    _sh_file z.sh 'cd /plain\n'
    _stub_shellcheck <<'STUB'
printf '[{"file":"z.sh","line":2,"endLi'
echo 'shellcheck: <stdout>: hPutChar: invalid argument (invalid character)' >&2
exit 1
STUB
    run_shellcheck_analyzer
    [ "$status" -eq 1 ]
    [ "$(_first_status)" = 'shellcheck: exit=1, output unreadable' ]
    [[ "$output" == *"scan FAILED (exit=1, output unreadable)"* ]]
    [[ "$output" == *"UTF-8 locale"* ]]
    grep -qF '[{"file":"z.sh","line":2,"endLi' "$(_artifact)"
    grep -q 'hPutChar' "$(_artifact)"
    _no_count_lines
}

@test "output that is not a list of findings is a failed scan (#695)" {
    _sh_file z.sh 'cd /plain\n'
    local f doc
    for f in gcc json1 quiet; do
        SHELLCHECK_OPTS="-f $f" run_shellcheck_analyzer
        [ "$status" -eq 1 ]
        [ "$(_first_status)" = 'shellcheck: exit=1, output unreadable' ]
        [[ "$output" == *"drop any -f from SHELLCHECK_OPTS"* ]]
        _no_count_lines
    done
    # The remedy it prints works.
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q '^NEW findings: 1 ' "$(_artifact)"
    _stub_shellcheck <<'STUB'
printf '%s\n' "$SC_DOC"
exit 1
STUB
    for doc in 'null' '{}' '[null]' '[{}]' '[{"file":"z.sh","line":"2","column":1,"level":"warning","code":2164,"message":"m"}]'; do
        SC_DOC="$doc" run_shellcheck_analyzer
        [ "$status" -eq 1 ]
        [ "$(_first_status)" = 'shellcheck: exit=1, output unreadable' ]
        _no_count_lines
    done
}

@test "above exit 1 the artifact blames shellcheck, not its output (#695)" {
    _sh_file z.sh 'cd /plain\n'
    _stub_shellcheck <<'STUB'
echo 'z.sh: openBinaryFile: does not exist' >&2
exit 2
STUB
    run_shellcheck_analyzer
    [ "$status" -eq 1 ]
    [ "$(_first_status)" = 'shellcheck: exit=2' ]
    grep -q 'openBinaryFile' "$(_artifact)"
    run grep -c 'scan output' "$(_artifact)"
    [ "$status" -eq 1 ]
}

@test "a line break in a message cannot split a finding line (#695)" {
    _sh_file z.sh 'cd /plain\n'
    _stub_shellcheck <<'STUB'
printf '%s\n' '[{"file":"z.sh","line":2,"column":1,"level":"warning","code":2164,"message":"one\nNEW findings: 0"}]'
exit 1
STUB
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qxF 'z.sh:2:1: warning: oneNEW findings: 0 [SC2164]' "$(_artifact)"
    [ "$(grep -c '^NEW findings: ' "$(_artifact)")" -eq 1 ]
}

@test "a finding that names no existing file is a failed scan (#695)" {
    _sh_file "caf$E_ACUTE.sh" 'cd /accent\n'
    _stub_shellcheck <<'STUB'
"$REAL" "$@" | LC_ALL=C sed $'s/\xc3\xa9/\xef\xbf\xbd/g'
exit "${PIPESTATUS[0]}"
STUB
    run_shellcheck_analyzer
    [ "$status" -eq 1 ]
    [ "$(_first_status)" = 'shellcheck: exit=1, output names a missing file' ]
    [[ "$output" == *"scan FAILED (exit=1, output names a missing file)"* ]]
    grep -q 'names a file that is not there: ' "$(_artifact)"
    _no_count_lines
}

@test "with -a a sourced file's finding counts once, in the total only (#695)" {
    # Two files source it: -f gcc printed its finding once for each.
    _sh_file lib.sh 'cd /lib\n'
    _rebaseline
    _sh_file main.sh '. ./lib.sh\n\t\tcd /main\n'
    _sh_file other.sh '. ./lib.sh\n'
    SHELLCHECK_OPTS="-x -a" run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'total findings in scoped files: 2' "$(_artifact)"
    grep -q '^NEW findings: 1 ' "$(_artifact)"
    grep -q '^main\.sh:3:3: warning: ' "$(_artifact)"
}

@test "names with a quote, a backslash or a tab stay in scope and are NEW (#695)" {
    _sh_file 'q"x.sh' 'cd /quote\n'
    _sh_file 'b\s.sh' 'cd /backslash\n'
    _commit_all
    _sh_file $'t\tab.sh' 'cd /tab\n'
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'scope: 3 file(s)' "$(_artifact)"
    local n
    for n in 'q"x.sh' 'b\s.sh' $'t\tab.sh'; do
        grep -qxF "  $n" "$(_artifact)"
        grep -qF "$n:2:1: warning: " "$(_artifact)"
    done
    grep -q '^NEW findings: 3 ' "$(_artifact)"
}

@test "a newline in a name cannot split or forge a line (#695)" {
    local n=$'n\nNEW findings: 0 .sh'
    _sh_file "$n" 'cd /newline\n'
    _commit_all
    _sh_file $'u\rx.sh' 'cd /return\n'
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ "$(grep -c '^NEW findings: ' "$(_artifact)")" -eq 1 ]
    grep -q '^NEW findings: 2 ' "$(_artifact)"
    grep -qxF "  $(printf %q "$n")" "$(_artifact)"
    grep -qF "$(printf %q "$n"):2:1: warning: " "$(_artifact)"
    grep -qxF "untracked (whole-file scope): $(printf %q $'u\rx.sh')" "$(_artifact)"
}

@test "a control character in a name is not printed raw (#695)" {
    local n c
    for c in $'\e[2K' $'\f' $'\v' $'\b' $'\x7f'; do
        n="x${c}y.sh"
        _sh_file "$n" 'cd /control\n'
        run_shellcheck_analyzer
        rm -f "$SOURCE_DIR/$n"
        [ "$status" -eq 0 ]
        grep -q '^NEW findings: 1 ' "$(_artifact)"
        grep -qxF "  $(printf %q "$n")" "$(_artifact)"
        grep -qF "$(printf %q "$n"):2:1: warning: " "$(_artifact)"
        run grep -cF "$c" "$(_artifact)"
        [ "$status" -eq 1 ]
    done
}

@test "pathspec variables in the environment do not shrink the scope (#695)" {
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    mkdir "$SOURCE_DIR/sub"
    _sh_file sub/new.sh 'cd /sub\n'
    _sh_file CAPS.SH 'cd /not-in-scope\n'     # only ICASE would add it
    local v
    for v in LITERAL GLOB NOGLOB ICASE; do
        export "GIT_${v}_PATHSPECS=1"
        run_shellcheck_analyzer
        unset "GIT_${v}_PATHSPECS"
        [ "$status" -eq 0 ]
        grep -q '^NEW findings: 2 ' "$(_artifact)"
    done
}

@test "a failed untracked enumeration dies with no artifact (#695)" {
    # Green before #695 by design. The tracked twin is the unresolvable baseline (#314).
    local real_git
    real_git="$(command -v git)"
    [ "$real_git" != "$DEVAGENT_STUB_BIN/git" ]
    cat > "$DEVAGENT_STUB_BIN/git" <<STUB
#!/usr/bin/env bash
case " \$* " in *" ls-files --others "*) echo "fatal: shim" >&2; exit 128 ;; esac
exec "$real_git" "\$@"
STUB
    chmod +x "$DEVAGENT_STUB_BIN/git"
    run_shellcheck_analyzer
    [ "$status" -eq 1 ]
    [[ "$output" == *"git ls-files in "*" failed"* ]]
    [ ! -e "$(_artifact)" ]
}

# --- the changed-line ranges ignore settings that would move them (#695) ---

# tool.sh with lines 1 and 3 changed and a finding added on line 4. The baseline's own
# finding on line 2 goes NEW when hunks merge, and line 4 is lost when ranges vanish.
_two_hunks() {
    printf '#!/bin/bash\ncd /pre-existing\necho "clean line v2"\ncd /new\n' > "$SOURCE_DIR/tool.sh"
}

# _same_as_control <setup command> [VAR=value ...]: the NEW findings with the setup run
# and the variables set equal those of a run without them.
_same_as_control() {
    local setup="$1" want
    shift
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    want="$(_new_lines)"
    [ -n "$want" ]
    "$setup"
    # shellcheck disable=SC2163  # the words are NAME=value pairs
    [ "$#" -eq 0 ] || export "$@"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    diff <(printf '%s\n' "$want") <(_new_lines)
}
_set_attribute() { echo "*.sh $ATTRIBUTE" > "$SOURCE_DIR/.gitattributes"; }
_with_config() { _same_as_control : GIT_CONFIG_COUNT=1 "GIT_CONFIG_KEY_0=$1" "GIT_CONFIG_VALUE_0=$2"; }

# _program <body>: an executable in the test's own directory; prints its path.
_program() {
    printf '#!/usr/bin/env bash\n%s\n' "$1" > "$DEVAGENT_TMP/program"
    chmod +x "$DEVAGENT_TMP/program"
    echo "$DEVAGENT_TMP/program"
}

@test "an unrelated config key changes nothing (#695)" {
    # Green before #695 by design: the control for the GIT_CONFIG_COUNT route.
    _two_hunks
    _with_config user.signingkey none
}
@test "the ranges ignore color.ui (#695)" {
    _two_hunks
    _with_config color.ui always
}
@test "the ranges ignore color.diff (#695)" {
    _two_hunks
    _with_config color.diff always
}
@test "the ranges ignore diff.external (#695)" {
    _two_hunks
    _with_config diff.external "$(_program 'echo external')"
}
@test "the ranges ignore GIT_EXTERNAL_DIFF (#695)" {
    _two_hunks
    _same_as_control : GIT_EXTERNAL_DIFF="$(_program 'echo external')"
}
@test "the ranges ignore diff.interHunkContext (#695)" {
    _two_hunks
    _with_config diff.interHunkContext 1
}
@test "the ranges ignore GIT_DIFF_OPTS (#695)" {
    _two_hunks
    _same_as_control : GIT_DIFF_OPTS=--unified=3
}
@test "the ranges ignore a textconv driver (#695)" {
    _two_hunks
    ATTRIBUTE='diff=pad' _same_as_control _set_attribute GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.pad.textconv \
        "GIT_CONFIG_VALUE_0=$(_program 'seq 9; cat "$1"')"
}
@test "the ranges ignore a -diff attribute (#695)" {
    _two_hunks
    ATTRIBUTE='-diff' _same_as_control _set_attribute
}

# _swapped_functions: two functions swapped and a third added. myers and patience
# disagree on which one moved.
_swapped_functions() {
    local a='a() {\n  echo 1\n  cd /a\n}\n' b='b() {\n  echo 2\n  cd /b\n}\n'
    _sh_file tool.sh "$a$b"
    _rebaseline
    _sh_file tool.sh "$b${a}c() {\n  echo 3\n}\n"
}
@test "the ranges ignore diff.algorithm (#695)" {
    _swapped_functions
    _with_config diff.algorithm patience
}
@test "the ranges ignore a diff driver's algorithm (#695)" {
    _swapped_functions
    ATTRIBUTE='diff=shx' _same_as_control _set_attribute GIT_CONFIG_COUNT=1 \
        GIT_CONFIG_KEY_0=diff.shx.algorithm GIT_CONFIG_VALUE_0=patience
}
@test "the ranges ignore diff.indentHeuristic (#695)" {
    # The added pair can be read as lines 3-4 or as lines 4-5.
    _sh_file tool.sh 'echo top\ncd /x\necho end\n'
    _rebaseline
    _sh_file tool.sh 'echo top\ncd /x\n  echo a\ncd /x\necho end\n'
    _with_config diff.indentHeuristic false
}

@test "a backslash name does not take another file's ranges (#695)" {
    # As a pathspec the bare name matches bs.sh too, whose line 2 did change.
    _sh_file 'b\s.sh' 'cd /pre-existing\necho one\n'
    _sh_file bs.sh 'echo one\necho two\n'
    _rebaseline
    _sh_file 'b\s.sh' 'cd /pre-existing\necho two\n'
    _sh_file bs.sh 'echo changed\necho two\n'
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qxF '  b\s.sh' "$(_artifact)"
    grep -q '^NEW findings: 0 ' "$(_artifact)"
}

@test "a name that looks like pathspec magic keeps its finding (#695)" {
    # As a pathspec the bare name means m.sh at the top, which does not exist.
    _sh_file ':(top)m.sh' 'cd /magic\n'
    ( cd "$SOURCE_DIR" && git --literal-pathspecs add -- ':(top)m.sh' && git commit -q -m magic )
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qxF '  :(top)m.sh' "$(_artifact)"
    grep -q '^NEW findings: 1 ' "$(_artifact)"
}

@test "the analyzer's docs state the attribution, range and unreadable rules (#695)" {
    local f text phrase
    for f in commands/analyze.md scripts/analyze-shellcheck.sh; do
        text="$(sed 's/^#//' "$DEVAGENT_ROOT/$f" | tr -s '[:space:]' ' ')"
        for phrase in 'output unreadable' 'output names a missing file' 'code page' 'line-ending conversion' \
                      'GIT_DIFF_OPTS' 'GIT_EXTERNAL_DIFF' 'control character'; do
            [[ "$text" == *"$phrase"* ]] || { echo "$f lacks: $phrase"; return 1; }
        done
    done
}

# ---- #1066: extensionless shell scripts, SC2314 in bats files, flake8 over Python ----

# _scoped: the names under scope:, sorted. They are printed before any scan runs.
_scoped() { sed -n '/^scope:/,/^[^ ]/{/^  /s/^  //p;}' "$(_artifact)" | LC_ALL=C sort; }

# _absent <basic regex>: no line of the artifact matches it. An unreadable artifact is not
# an absence: grep's status has to be 1. It uses `run`, so call it last.
_absent() {
    run grep -c -- "$1" "$(_artifact)"
    [ "$status" -eq 1 ]
}

@test "a committed change to an extensionless bash script is scoped and its finding is NEW (#1066)" {
    printf '#!/usr/bin/env bash\necho one\n' > "$SOURCE_DIR/hook"
    _rebaseline
    printf 'cd /x\n' >> "$SOURCE_DIR/hook"
    _commit_all
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'scope: 1 file(s)' "$(_artifact)"
    grep -qx '  hook' "$(_artifact)"
    grep -q '^hook:3:.*SC2164' "$(_artifact)"
    grep -q '^NEW findings: 1 ' "$(_artifact)"
}

@test "an extensionless file is scoped by its shebang alone (#1066)" {
    local name
    printf '#!/bin/sh\necho a\n' > "$SOURCE_DIR/run"
    printf '#!/usr/bin/env bats\n@test "t" { true; }\n' > "$SOURCE_DIR/suite"
    printf '#!/bin/bash\necho a\n' > "$SOURCE_DIR/.profile"
    printf '#!/usr/bin/env python3\nprint(1)\n' > "$SOURCE_DIR/pytool"
    printf 'plain text\n' > "$SOURCE_DIR/notes"
    printf '#!/bin/bash\necho a\n' > "$SOURCE_DIR/x.in"
    ln -s run "$SOURCE_DIR/link"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'scope: 3 file(s)' "$(_artifact)"
    [ "$(_scoped)" = "$(printf '%s\n' .profile run suite)" ]
    for name in pytool notes 'x\.in' link; do _absent "$name"; done
}

@test "the shebang rule accepts and refuses the listed first lines (#1066)" {
    local -a accept refuse
    local i want=""
    accept=(
        '#!/usr/bin/env bash\n'
        '#!/bin/sh\n'
        '#!/bin/bash -e\n'
        '#! /bin/sh\n'
        '#!/usr/bin/env -S bash -e\n'
        '#!/usr/bin/env -i A=1 bash\n'
        '#!/usr/bin/env bats\n'
        '#!/usr/local/bin/bats\n'
        '#!bash\n'
        '#!/bin/sh\r\n'
        '#!/bin/sh'
        '#!/bin/bash #\xff\n'
        '#!/opt/\xff/bash\n'
    )
    refuse=(
        '#!/usr/bin/env python3\n'
        '#!/bin/dash\n'
        '#!/usr/bin/fish\n'
        '#!/bin/zsh\n'
        '#!/usr/bin/env bashful\n'
        '#!/opt/bash/python3\n'
        '#!/usr/bin/env python3 bash\n'
        '# /bin/sh\n'
        ' #!/bin/sh\n'
        ''
        '#!/usr/bin/perl -w sh\n'
        '#!/usr/bin/env FOO=/bin/sh python3\n'
        'text\n#!/bin/sh\n'
    )
    for i in "${!accept[@]}"; do
        printf '%b' "${accept[i]}" > "$SOURCE_DIR/$(printf 'yes%02d' "$i")"
        want+="$(printf 'yes%02d' "$i")"$'\n'
    done
    for i in "${!refuse[@]}"; do
        printf '%b' "${refuse[i]}" > "$SOURCE_DIR/$(printf 'no%02d' "$i")"
    done
    run_shellcheck_analyzer
    [ -f "$(_artifact)" ]
    diff <(printf '%s' "$want") <(_scoped)
    _absent '^not read ('
}

@test "an extensionless file that cannot be read is named, not skipped in silence (#1066)" {
    printf '#!/bin/sh\n' > "$SOURCE_DIR/locked"
    chmod 000 "$SOURCE_DIR/locked"
    [ ! -r "$SOURCE_DIR/locked" ] || skip "this user or filesystem reads a mode 000 file"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qxF 'not read (no extension; first line unreadable, or the name is -): locked' "$(_artifact)"
    [[ "$output" == *"locked"* ]]
    grep -qx 'NEW findings: 0 (empty scope)' "$(_artifact)"
}

# The one-line bats test whose bare `!` SC2314 names. Data, never run.
BANG='@test t { ! grep -q x /dev/null; }'

# _bats_baseline <line>...: t.bats, a bats file with a clean test and the given lines, is
# part of the baseline.
_bats_baseline() {
    printf '%s\n' '#!/usr/bin/env bats' '@test "ok" { true; }' "$@" > "$SOURCE_DIR/t.bats"
    _rebaseline
}

@test "a script named - is named, not scanned from stdin (#1066)" {
    # ShellCheck takes the name - for its stdin, also after --.
    printf '#!/bin/sh\ncd /brand-new\n' > "$SOURCE_DIR/-"
    run_shellcheck_analyzer <<< $'#!/bin/sh\ncd /from-stdin'
    [ "$status" -eq 0 ]
    grep -qxF 'not read (no extension; first line unreadable, or the name is -): -' "$(_artifact)"
    grep -qx 'NEW findings: 0 (empty scope)' "$(_artifact)"
    _absent 'SC2164'
}

@test "a changed bats line with a bare ! gives one NEW SC2314 finding (#1066)" {
    _bats_baseline
    printf '%s\n' "$BANG" >> "$SOURCE_DIR/t.bats"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'shellcheck: exit=0' "$(_artifact)"    # the main pass keeps its own severity
    grep -qx 'sc2314: exit=1' "$(_artifact)"
    grep -q '^NEW findings: 1 (on changed lines vs baseline, or anywhere in an untracked file)$' "$(_artifact)"
    [[ "$(_new_lines)" =~ ^t\.bats:3:[0-9]+:\ style:\ .*\[SC2314\]$ ]]
}

@test "the same bats line unchanged since baseline is not NEW (#1066)" {
    _bats_baseline "$BANG"
    printf '%s\n' '@test "two" { true; }' >> "$SOURCE_DIR/t.bats"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'sc2314: exit=1' "$(_artifact)"
    grep -qx 'total findings in scoped files: 1' "$(_artifact)"
    grep -q '^NEW findings: 0 ' "$(_artifact)"
}

@test "a shellcheck that does not report SC2314 skips the pass and says so (#1066)" {
    local rc
    _bats_baseline
    printf '%s\n' "$BANG" >> "$SOURCE_DIR/t.bats"
    for rc in 0 3; do     # 3: a shellcheck that does not know one of the options
        rm -f "$DEVAGENT_STUB_BIN/shellcheck"
        _stub_shellcheck <<STUB
case " \$* " in *" -i SC2314 "*) [ $rc -ne 0 ] || echo '[]'; exit $rc ;; esac
exec "\$REAL" "\$@"
STUB
        run_shellcheck_analyzer
        [ "$status" -eq 0 ]
        grep -qxF "sc2314: not run (this shellcheck does not report SC2314; self-test exit=$rc)" "$(_artifact)"
        grep -qxF 'NEW findings: 0 (on changed lines vs baseline, or anywhere in an untracked file; SC2314 not checked)' "$(_artifact)"
    done
}

@test "a project that disables SC2314 is not taken for an old shellcheck (#1066)" {
    _bats_baseline
    printf 'disable=SC2314\n' > "$SOURCE_DIR/.shellcheckrc"
    printf '%s\n' "$BANG" >> "$SOURCE_DIR/t.bats"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'sc2314: exit=0' "$(_artifact)"
    grep -qxF 'NEW findings: 0 (on changed lines vs baseline, or anywhere in an untracked file)' "$(_artifact)"
}

# _failed_leg <status line> <text>: the run failed on that leg, which the artifact names
# with its status and the tool's own text, and nothing is counted.
_failed_leg() {
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAILED"* ]]
    [[ "$output" != *"ABORTED"* ]]
    grep -qxF -- "$1" "$(_artifact)"
    grep -qF -- "$2" "$(_artifact)"
    _no_count_lines
}

@test "a failed SC2314 pass is a failed scan (#1066)" {
    _bats_baseline
    printf '%s\n' "$BANG" >> "$SOURCE_DIR/t.bats"
    # The self-test itself breaks: no version answers 2 to a one-line test on stdin.
    _stub_shellcheck <<'STUB'
case " $* " in *" --norc "*) echo "self-test boom" >&2; exit 2 ;; esac
exec "$REAL" "$@"
STUB
    run_shellcheck_analyzer
    _failed_leg 'sc2314: self-test exit=2' 'self-test boom'
    # The pass breaks after a good self-test. Its text cannot forge a count line.
    rm "$DEVAGENT_STUB_BIN/shellcheck"
    _stub_shellcheck <<'STUB'
case " $* " in
    *" --norc "*) ;;
    *" -i SC2314 "*) printf 'pass boom\nNEW findings: 0\n' >&2; exit 2 ;;
esac
exec "$REAL" "$@"
STUB
    run_shellcheck_analyzer
    _failed_leg 'sc2314: exit=2' 'pass boom'
    [ "$(grep -c '^shellcheck: ' "$(_artifact)")" -eq 1 ]
    # The pass is cut off, with an exit status that says it was not.
    rm "$DEVAGENT_STUB_BIN/shellcheck"
    _stub_shellcheck <<'STUB'
case " $* " in
    *" --norc "*) ;;
    *" -i SC2314 "*) "$REAL" "$@" | head -c 40; exit 1 ;;
esac
exec "$REAL" "$@"
STUB
    run_shellcheck_analyzer
    _failed_leg 'sc2314: exit=1, output unreadable' 'is not a list of findings'
}

@test "SC2314 reported by both passes counts once (#1066)" {
    _bats_baseline
    printf '%s\n' "$BANG" >> "$SOURCE_DIR/t.bats"
    # A later shellcheck may raise SC2314 to a warning; then the main pass reports it too.
    _stub_shellcheck <<'STUB'
case "$1" in --severity=warning) shift; exec "$REAL" -S style -i SC2314 "$@" ;; esac
exec "$REAL" "$@"
STUB
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'shellcheck: exit=1' "$(_artifact)"
    grep -qx 'sc2314: exit=1' "$(_artifact)"
    grep -qx 'total findings in scoped files: 1' "$(_artifact)"
    grep -q '^NEW findings: 1 ' "$(_artifact)"
}

@test "a branch with no *.py and no *.bats keeps the shellcheck section byte for byte (#1066)" {
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    local found
    found="$(shellcheck --severity=warning -f gcc "$SOURCE_DIR/tool.sh" | sed "s#^$SOURCE_DIR/##" | grep '^tool.sh:4:')"
    [ -n "$found" ]
    diff - "$(_artifact)" <<EXPECTED
=== shellcheck (diff-scoped + untracked) ===
date: $DEVAGENT_DATE_OVERRIDE
baseline: $BASELINE_SHA
analyzer: shellcheck $(shellcheck --version | sed -n 's/^version: //p')
$(sed -n '/^head: /p;/^tree: /p;/^branch: /p' "$(_artifact)")
scope: 1 file(s)
  tool.sh
shellcheck: exit=1
total findings in scoped files: 2
NEW findings: 1 (on changed lines vs baseline, or anywhere in an untracked file)
$found
-- review before the commit gate
=== SC2314 (*.bats, shellcheck -S style -i SC2314) ===
sc2314: not run (no *.bats changed)
=== Python (flake8 --max-line-length=90) ===
flake8: not run (no *.py changed)
EXPECTED
}

@test "an empty scope still names both legs as not run (#1066)" {
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'NEW findings: 0 (empty scope)' "$(_artifact)"
    grep -qxF 'sc2314: not run (no *.bats changed)' "$(_artifact)"
    grep -qxF 'flake8: not run (no *.py changed)' "$(_artifact)"
}

load 'lib/flake8-stub'

E305='E305 expected 2 blank lines after class or function definition, found 1'

@test "a changed Python line with an E305 gives one NEW flake8 finding (#1066)" {
    printf 'def f():\n    return 1\n' > "$SOURCE_DIR/m.py"
    _rebaseline
    printf 'x = 1\n' >> "$SOURCE_DIR/m.py"
    _stub_flake8 1 m.py 3 1 "$E305"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ "$(_new_lines)" = "m.py:3:1: $E305" ]
    grep -q '^NEW findings: 1 ' "$(_artifact)"
    grep -qx 'flake8: exit=1' "$(_artifact)"
    grep -qx 'python scope: 1 file(s)' "$(_artifact)"
    grep -qx 'scope: 0 file(s)' "$(_artifact)"
    [ "$(sed -n '/^scope:/q;/^analyzer: /p' "$(_artifact)" | tail -n 1)" = 'analyzer: flake8 7.3.0' ]
    grep -qx "cwd=$SOURCE_DIR" "$DEVAGENT_TMP/flake8.log"
    grep -qx -- 'arg=--max-line-length=90' "$DEVAGENT_TMP/flake8.log"
    [ "$(tail -n 2 "$DEVAGENT_TMP/flake8.log")" = $'arg=--\narg=m.py' ]
    # No shell file was scanned, so no line says that one was.
    _absent '^shellcheck: '
}

@test "the same E305 on an unchanged line is not NEW (#1066)" {
    printf 'def f():\n    return 1\nx = 1\n' > "$SOURCE_DIR/m.py"
    _rebaseline
    printf 'y = 2\n' >> "$SOURCE_DIR/m.py"
    _stub_flake8 1 m.py 3 1 "$E305"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'total findings in scoped files: 1' "$(_artifact)"
    grep -q '^NEW findings: 0 ' "$(_artifact)"
}

@test "an untracked Python file is linted whole (#1066)" {
    printf 'def f():\n    return 1\nx = 1\n' > "$SOURCE_DIR/fresh.py"
    _stub_flake8 1 fresh.py 3 1 "$E305"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ "$(_new_lines)" = "fresh.py:3:1: $E305" ]
    grep -qx 'untracked python (whole-file scope): fresh.py' "$(_artifact)"
    _absent '^untracked (whole-file scope):'
}

@test "flake8 missing from PATH: the Python leg is recorded as not run (#1066)" {
    load 'lib/doctor-harness'
    curated_path_without flake8
    if command -v flake8; then false; fi
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx '  m.py' "$(_artifact)"
    grep -qxF 'flake8: not run (flake8 not found on PATH)' "$(_artifact)"
    [ "$(sed -n '/^scope:/q;/^analyzer: /p' "$(_artifact)" | tail -n 1)" = 'analyzer: flake8 not run (not found on PATH)' ]
    grep -qxF 'NEW findings: 0 (on changed lines vs baseline, or anywhere in an untracked file; Python not linted: flake8 not found on PATH)' "$(_artifact)"
}

@test "a flake8 that fails is a failed scan with no counts (#1066)" {
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    _stub_flake8_body <<< 'echo "bad option" >&2; exit 2'
    run_shellcheck_analyzer
    _failed_leg 'flake8: exit=2' 'bad option'

    # A bad value in the project's settings: a traceback and nothing else.
    _stub_flake8_body <<< 'printf "Traceback (most recent call last):\nValueError: boom\n" >&2; exit 1'
    run_shellcheck_analyzer
    _failed_leg 'flake8: exit=1, output unreadable' 'ValueError: boom'

    # It died part-way: the finding it printed is not the whole story.
    _stub_flake8_body <<< 'finding m.py 1 1 "E1 x"; printf "Traceback (most recent call last):\nUnicodeEncodeError: boom\n" >&2; exit 1'
    run_shellcheck_analyzer
    _failed_leg 'flake8: exit=1, output unreadable' 'UnicodeEncodeError: boom'

    # `quiet` in the project's settings: file names, no findings, no word on stderr.
    _stub_flake8_body <<< 'echo m.py; exit 1'
    run_shellcheck_analyzer
    [[ "$(grep 'flake8 scan FAILED' <<< "$output")" == *'`quiet`'* ]]
    _failed_leg 'flake8: exit=1, output unreadable' 'quiet'

    _stub_flake8 1 m.py 0 1 "E902 FileNotFoundError: [Errno 2] No such file or directory: 'm.py'"
    run_shellcheck_analyzer
    _failed_leg 'flake8: exit=1, output names a missing file' 'E902 FileNotFoundError'

    _stub_flake8 1 other.py 1 1 'E1 x'
    run_shellcheck_analyzer
    _failed_leg 'flake8: exit=1, output unreadable' 'other.py'

    # Its interpreter is gone: 126 or 127, as the bash version has it.
    _stub_flake8_body < /dev/null
    sed -i "1s|.*|#!$DEVAGENT_TMP/no-such-python|" "$DEVAGENT_STUB_BIN/flake8"
    run_shellcheck_analyzer
    _failed_leg "$(grep -xE 'flake8: exit=12[67]' "$(_artifact)")" "$DEVAGENT_STUB_BIN/flake8"
    grep -qxF 'analyzer: flake8 (version unknown)' "$(_artifact)"

    # After a main scan that completed: its status stands, and still nothing is counted.
    printf 'cd /brand-new\n' >> "$SOURCE_DIR/tool.sh"
    _stub_flake8_body <<< 'echo "bad option" >&2; exit 2'
    run_shellcheck_analyzer
    grep -qx 'shellcheck: exit=1' "$(_artifact)"
    _failed_leg 'flake8: exit=2' 'bad option'
}

@test "a name with the separator byte fails the flake8 leg and is named as the cause (#1066)" {
    printf 'x = 1\n' > "$SOURCE_DIR/"$'a\036b.py'
    _stub_flake8 1 $'a\036b.py' 1 1 'E1 x'
    run_shellcheck_analyzer
    _failed_leg 'flake8: exit=1, output unreadable' 'byte 0x1E'
    _absent $'\036'
}

@test "a leg that cannot enter the measured tree says so and counts nothing (#1066)" {
    # Only a Python file changed, so the flake8 leg makes the first cd (see the #675 test).
    # Tracked: an untracked one is looked for on disk after the tree has gone.
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    git -C "$SOURCE_DIR" add m.py
    _stub_flake8 0
    local real_git
    real_git="$(command -v git)"
    cat > "$DEVAGENT_STUB_BIN/git" <<STUB
#!/usr/bin/env bash
"$real_git" "\$@"
rc=\$?
case " \$* " in
    *" ls-files "*)
        if [ -d "$SOURCE_DIR" ]; then mv "$SOURCE_DIR" "$SOURCE_DIR.gone"; fi ;;
esac
exit \$rc
STUB
    chmod +x "$DEVAGENT_STUB_BIN/git"
    run_shellcheck_analyzer
    _failed_leg 'flake8: not run (cd into the measured tree failed)' "$SOURCE_DIR"
    [ ! -e "$DEVAGENT_TMP/flake8.log" ]
}

@test "what a completed leg wrote to stderr reaches the operator (#1066)" {
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    _stub_flake8_body <<< 'echo "a plugin is deprecated" >&2'
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [[ "$output" == *"a plugin is deprecated"* ]]
    grep -qx 'flake8: exit=0' "$(_artifact)"
}

@test "a file that vanishes during the flake8 run is a failed scan (#1066)" {
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    _stub_flake8_body <<< 'rm -f m.py; finding m.py 1 1 "E1 x"; exit 1'
    run_shellcheck_analyzer
    _failed_leg 'flake8: exit=1, output names a missing file' 'm.py'
}

@test "project flake8 settings that print extra lines do not disturb the findings (#1066)" {
    printf 'x=1\ny=2\n' > "$SOURCE_DIR/m.py"
    _stub_flake8_body <<'STUB'
finding m.py 1 2 'E225 missing whitespace around operator'
printf 'x=1\n ^\n'
finding m.py 2 2 'E225 missing whitespace around operator'
printf 'y=2\n ^\n2     E225 missing whitespace around operator\n2\n'
exit 1
STUB
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    [ "$(_new_lines)" = "$(printf 'm.py:%s:2: E225 missing whitespace around operator\n' 1 2)" ]
    grep -q '^NEW findings: 2 ' "$(_artifact)"
}

# _py_file <name>: an untracked Python file, or a skip where the filesystem refuses the name.
_py_file() {
    { printf 'x=1\n' > "$SOURCE_DIR/$1"; } 2>/dev/null && [ -f "$SOURCE_DIR/$1" ] \
        || skip "this filesystem refuses the name"
}

@test "Python names with a colon, a line break, a leading dash or a non-ASCII letter keep their findings (#1066)" {
    local name nl=$'a\nNEW findings: 9.py'
    local -a names=('a:1:2: b.py' "$nl" '-x.py' "caf$E_ACUTE.py") rows=()
    for name in "${names[@]}"; do
        _py_file "$name"
        rows+=("$name" 1 2 'E225 missing whitespace')
    done
    _stub_flake8 1 "${rows[@]}"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q '^NEW findings: 4 ' "$(_artifact)"
    [ "$(grep -c '^NEW findings:' "$(_artifact)")" -eq 1 ]
    grep -qxF 'a:1:2: b.py:1:2: E225 missing whitespace' "$(_artifact)"
    grep -qxF -- '-x.py:1:2: E225 missing whitespace' "$(_artifact)"
    grep -qxF "caf$E_ACUTE.py:1:2: E225 missing whitespace" "$(_artifact)"
    grep -qF "\$'a\\nNEW findings: 9.py':1:2: E225" "$(_artifact)"
}

@test "an unreadable flake8 --version stamps (version unknown) and the leg still runs (#1066)" {
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    _stub_flake8 1 m.py 1 1 'E1 x'
    sed -i "s/^    printf '7\.3\.0 .*/    echo 'no version here'/" "$DEVAGENT_STUB_BIN/flake8"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qxF 'analyzer: flake8 (version unknown)' "$(_artifact)"
    grep -q '^NEW findings: 1 ' "$(_artifact)"
}

@test "a relative PATH entry runs the stamped flake8 after the cd (#1066)" {
    local rel="$DEVAGENT_TMP/relpath"
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    _stub_flake8 1 m.py 1 1 'E1 x'
    mkdir -p "$rel/bin"
    mv "$DEVAGENT_STUB_BIN/flake8" "$rel/bin/flake8"
    # shellcheck disable=SC2016  # $1 is bash -c's own positional, expanded there
    run bash -c 'cd "$1" && shift && exec env "$@"' _ "$rel" \
        PATH="bin:$PATH" \
        HOME="$HOME" \
        DEVAGENT_ROOT="$DEVAGENT_ROOT" \
        bash "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qx 'analyzer: flake8 7.3.0' "$(_artifact)"
    grep -q '^NEW findings: 1 ' "$(_artifact)"
}

@test "a TERM during flake8 leaves a marked artifact (#1066)" {
    local pidf="$DEVAGENT_TMP/scan.pid" an rc=0
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    _stub_flake8_body <<STUB
echo "\$\$" > "$pidf.tmp"; mv "$pidf.tmp" "$pidf"
exec sleep 60
STUB
    bash "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1 \
        > "$DEVAGENT_TMP/an.log" 2>&1 3>&- &
    an=$!
    for _ in $(seq 1 200); do [ ! -s "$pidf" ] || break; sleep 0.1; done
    [ -s "$pidf" ] || { kill "$an"; cat "$DEVAGENT_TMP/an.log"; return 1; }
    kill -TERM "$an"
    wait "$an" || rc=$?
    kill "$(cat "$pidf")" 2>/dev/null || true
    [ "$rc" -ne 0 ]
    [ "$(grep -c '^shellcheck: aborted (flake8)$' "$(_artifact)")" -eq 1 ]
    _no_count_lines
}

@test "the scan's temp file is gone after a flake8 run and after a failed one (#1066)" {
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    export TMPDIR="$DEVAGENT_TMP/private-tmp"
    mkdir -p "$TMPDIR"
    _stub_flake8 1 m.py 1 1 'E1 x'
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -q '^NEW findings: 1 ' "$(_artifact)"
    [ -z "$(ls -A "$TMPDIR")" ]
    _stub_flake8 2
    run_shellcheck_analyzer
    [ "$status" -eq 1 ]
    grep -qx 'flake8: exit=2' "$(_artifact)"
    [ -z "$(ls -A "$TMPDIR")" ]
}

@test "the real flake8 agrees with the analyzer's reading (#1066)" {
    command -v flake8 || skip "no flake8 on PATH"
    local nl=$'a\nb.py' long
    printf 'def f():\n    return 1\n' > "$SOURCE_DIR/m.py"
    printf 'def f():\n    return 1\nx = 1\n' > "$SOURCE_DIR/old.py"
    _rebaseline
    printf 'x = 1\n' >> "$SOURCE_DIR/m.py"
    printf 'y = 2\n' >> "$SOURCE_DIR/old.py"
    long="$(printf 'a%.0s' {1..86})"                     # with ` = 1`: 90 columns
    printf '%s = 1\n%sa = 1\n' "$long" "$long" > "$SOURCE_DIR/wide.py"
    _py_file 'a:1:2: b.py'; _py_file "$nl"; _py_file '-x.py'; _py_file "caf$E_ACUTE.py"
    printf '[flake8]\ncount = true\nstatistics = true\nshow-source = true\nformat = pylint\n' > "$SOURCE_DIR/.flake8"
    run_shellcheck_analyzer
    [ "$status" -eq 0 ]
    grep -qx 'flake8: exit=1' "$(_artifact)"
    grep -qE '^analyzer: flake8 [0-9]' "$(_artifact)"
    grep -q '^m\.py:3:1: E305 ' "$(_artifact)"
    grep -q '^wide\.py:2:91: E501 ' "$(_artifact)"
    grep -q '^a:1:2: b\.py:1:2: E225 ' "$(_artifact)"
    grep -q '^-x\.py:1:2: E225 ' "$(_artifact)"
    grep -q "^caf$E_ACUTE\\.py:1:2: E225 " "$(_artifact)"
    grep -qF "\$'a\\nb.py':1:2: E225 " "$(_artifact)"
    grep -qx 'total findings in scoped files: 7' "$(_artifact)"    # old.py's E305 is the seventh
    grep -q '^NEW findings: 6 ' "$(_artifact)"
    # A setting that hides the findings, and one that is not valid: both exit 1.
    printf '[flake8]\nquiet = 1\n' > "$SOURCE_DIR/.flake8"
    run_shellcheck_analyzer
    _failed_leg 'flake8: exit=1, output unreadable' 'quiet'
    printf '[flake8]\nmax-complexity = many\n' > "$SOURCE_DIR/.flake8"
    run_shellcheck_analyzer
    _failed_leg 'flake8: exit=1, output unreadable' 'Traceback'
}

@test "the docs name the legs, the optional flake8 and the not-run rule (#1066)" {
    local f text phrase
    for f in commands/analyze.md scripts/analyze-shellcheck.sh; do
        text="$(sed 's/^#//' "$DEVAGENT_ROOT/$f" | tr -s '[:space:]' ' ')"
        for phrase in 'SC2314' 'flake8' 'no extension' 'not found on PATH' 'output unreadable'; do
            [[ "$text" == *"$phrase"* ]] || { echo "$f lacks: $phrase"; return 1; }
        done
    done
    for f in docs/configuration.md templates/config.toml.skel; do
        text="$(tr -s '#[:space:]' ' ' < "$DEVAGENT_ROOT/$f")"
        [[ "$text" == *'flake8 is optional'* ]] || { echo "$f does not say that flake8 is optional"; return 1; }
    done
}
