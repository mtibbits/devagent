#!/usr/bin/env bats
# tests/preship-delta-check.bats - #1241 Task 4: `preship-preflight.sh delta-check`,
# the post-check of a delta-mode preship run. It accepts the artifact (logs and
# prints `delta carried <c>/<n> criteria, <f>/<m> findings`, exit 0) or refuses it
# (moves it to analysis/rejected/, logs `mode full (delta-check: <reason>)`, prints
# `delta-check: refused: <reason>`, exit 3); every exit removes .preship-delta.
# Every leg goes through _run, which runs the real steps in the command's order
# (tests/helpers/preship-delta-check.bash). The bound reports and the two accepted
# artifacts are fixture files; a refusal leg writes its artifact from the frame in
# _artifact, so the leg shows the one part that is refused beside its reason.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
# shellcheck disable=SC2016  # printf formats hold literal backticks and $
# shellcheck disable=SC2030,SC2031  # each @test runs in its own subshell
# shellcheck disable=SC2329  # a leg's pdc_before_check is called by pdc_run
load 'helpers/common'
load 'helpers/preship-delta-check'
bats_require_minimum_version 1.5.0

setup() {
    devagent_test_setup
    pdc_setup
    BOUND="$PDC_FIX/check-bound.md"
    ART="$DEVAGENT_TMP/artifact-template.md"
    REJ="$ISSUE_DIR/analysis/rejected"
    AC1='AC1. The tool keeps its state'
    F1='F1. MAJOR: the tool read a stale listing'
    # _artifact's parts; a leg changes the one it is about.
    MODEL='agent-default (preship-verifier)'   # the stamp when no tier is configured
    BLOCK='ok 1 keeps its state'               # the batched run's result lines
    S1="$(_carry @VH@ "$AC1")"                 # section 1: AC1 carried
    S2="$(_entry "$F1")"                       # section 2: F1 run again
    ERR=""                                     # what delta-check says on stderr
}
teardown() { devagent_test_teardown; }

_run() { pdc_run "$@"; }

# ---- the artifact ------------------------------------------------------------------

# _entry <label>: the item <label> of the bound fixture check-bound.md, from its
# `### ` line through its last non-blank line.
_entry() {
    awk -v h="### $1" '
        $0 == h { on = 1; print; next }
        on && /^##/ { exit }
        on && /^[ \t]*$/ { held = held $0 "\n"; next }
        on { printf "%s", held; held = ""; print }
    ' "$BOUND"
}

# _carry <sha> <label> [content]: an item that carries the bound entry <label>
# from <sha>; [content] stands in for the fence's content.
_carry() {
    local content="${3-$(_entry "$2")}"
    [ -n "$content" ] || { echo "_carry: no item '$2' in $BOUND" >&2; return 1; }
    printf '### %s\ncarried from %s\n````\n%s\n````\n' "$2" "$1" "$content"
}

# _artifact: write $ART, the report of a delta run, from MODEL, BLOCK (empty: no
# block), S1 and S2.
_artifact() {
    {
        printf 'context: subagent\nmodel: %s\nmode: delta from @VH@\n' "$MODEL"
        printf '# Preship verification: Issue-1\n\n## 1. Acceptance criteria executed: PASS\n\n'
        [ -z "$BLOCK" ] || printf 'Batched carried tests:\n```\n$ bats tests/keep.bats\n%s\n```\n\n' "$BLOCK"
        printf '%s\n\n## 2. Findings applied and committed: PASS\n\n%s\n\n' "$S1" "$S2"
        printf '## 3. Push preview: PASS\nClean.\n\n## 4. Evidence cross-check: PASS\nGreen.\n\n'
        printf '## 5. Spec-touch: PASS\nMatches.\n\n'
        printf 'Pinned head: @PIN@\nTree at end: clean\nVerdict: PASS\n'
    } > "$ART"
}

# ---- what a run left ---------------------------------------------------------------

# _newlog: the log lines delta-check wrote, without their time stamps.
_newlog() { tail -n "+$((PDC_LOG_LINES + 1))" "$CL" | sed -E 's/^- [0-9-]+ [0-9:]+  //'; }

_show() {
    printf 'status %s\nstdout: %s\nstderr: %s\nnew log lines:\n%s\n' "$status" "$output" "$stderr" "$(_newlog)"
}

# _refused <reason> [n]: exit 3 and exactly `delta-check: refused: <reason>`; the
# artifact byte for byte in analysis/rejected/ under the <n>th name (default 1)
# and no preship.md; one new log line, `mode full (delta-check: <reason>)`; no
# .preship-delta.
_refused() {
    local rel="2026-07-09-preship-delta-refused${2:-1}.md"
    [ "$status" -eq 3 ] || { _show; return 1; }
    [ "$output" = "delta-check: refused: $1" ] || { _show; return 1; }
    [ "$stderr" = "$ERR" ] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$REJ/$rel"
    [ ! -e "$ISSUE_DIR/preship.md" ]
    [ "$(_newlog)" = "preship: mode full (delta-check: $1)" ] || { _show; return 1; }
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
}

# _accepted <c>/<n> <f>/<m>: exit 0 and exactly the `delta carried` line, on
# stdout and as the one new log line; preship.md byte for byte as written; nothing
# in analysis/rejected/; no .preship-delta.
_accepted() {
    local line="delta carried $1 criteria, $2 findings"
    [ "$status" -eq 0 ] || { _show; return 1; }
    [ "$output" = "$line" ] || { _show; return 1; }
    [ -z "$stderr" ] || { _show; return 1; }
    [ "$(_newlog)" = "preship: $line" ] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"
    [ -z "$(ls -A "$REJ" 2>/dev/null)" ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
}

# _state <key>: the issue's state value, as the step scripts read it.
_state() {
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"
        for l in paths io config state active; do . "$DEVAGENT_ROOT/scripts/lib/$l.sh"; done
        state_ctx_get "$2" "$3" Issue-1
    ' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$1"
}

# ---- accepted ----------------------------------------------------------------------

@test "#1241 delta-check: a correct carry of one criterion and one finding is accepted" {
    # The fixture also holds a criterion run again (counted), and a `### Rule 1a`
    # and a `### What neither report has read` heading (no entry: not counted).
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    _accepted 1/2 1/1
    # The run goes on as any run does.
    run pdc_pvh verdict
    [ "$status" -eq 0 ]
    [ "$output" = "verdict pass $PIN" ]
    run pdc_pvh record
    [ "$status" -eq 0 ]
    [ "$(_state verified_head)" = "$PIN" ]
    [ "$(_state verified_by)" = preship ]
}

@test "#1241 delta-check: nothing carried is accepted as 0/<n>, 0/<m>" {
    BLOCK=""
    S1="$(_entry "$AC1")"$'\n\n'"$(_entry 'AC3. The tool moves a file')"
    _artifact
    _run "$BOUND" "$ART"
    _accepted 0/2 0/1
}

@test "#1241 delta-check: a carry of a carry is accepted" {
    # The bound report is a delta report: its AC1 was carried from @ORIG@, and the
    # artifact repeats that line and the fence's content; its F1 is plain there, so
    # the artifact carries it from the bound report's own pinned head.
    _run "$PDC_FIX/check-bound-carried.md" "$PDC_FIX/check-artifact-carried.md"
    _accepted 1/2 1/1
}

# ---- refused: issue.md's Post-check refusals criterion, in its order ------------------

@test "#1241 delta-check refuses: a criterion whose batched line is ok 3 <name> # skip" {
    BLOCK='ok 3 keeps its state # skip'
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: no passing line for tests/keep.bats::keeps its state"
}

@test "#1241 delta-check refuses: a criterion whose test file is in the change list" {
    BLOCK='ok 1 moves'
    S1="$(_carry @VH@ 'AC3. The tool moves a file')"
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC3. The tool moves a file: tests/moves.bats changed since ${VH:0:7}"
}

@test "#1241 delta-check refuses: a criterion whose excerpt holds a deferred to CI at merge: line" {
    S1="$(_carry @VH@ 'AC4. The unit check is green at the merged head')"
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC4. The unit check is green at the merged head: holds more than its tests line"
}

@test "#1241 delta-check refuses: a finding whose fix file is in the change list" {
    S2="$(_carry @VH@ 'F2. MAJOR: the other tool kept a stale count')"
    _artifact
    _run "$BOUND" "$ART"
    _refused "F2. MAJOR: the other tool kept a stale count: src/other.sh changed since ${VH:0:7}"
}

@test "#1241 delta-check refuses: a finding whose excerpt mentions a file its fix files: line omits" {
    S2="$(_carry @VH@ 'F3. MAJOR: the guide and the tool disagreed about which listing is read first')"
    _artifact
    _run "$BOUND" "$ART"
    # the label is cut to 60 characters
    _refused "F3. MAJOR: the guide and the tool disagreed about which list: mentions docs/guide.md, which fix files omits"
}

@test "#1241 delta-check refuses: a finding whose excerpt is trimmed short of its fix files: line" {
    S2="$(_carry @VH@ "$F1" "$(_entry "$F1" | sed '$d')")"
    _artifact
    # the excerpt ends one line early
    [ "$(grep -c '^Located in' "$ART")" -eq 1 ]
    [ "$(grep -c '^fix files: ' "$ART")" -eq 0 ]
    _run "$BOUND" "$ART"
    _refused "F1. MAJOR: the tool read a stale listing: excerpt is not a whole entry of section 2"
}

@test "#1241 delta-check refuses: an excerpt naming wbs-parser.py when two tracked files have that name" {
    S2="$(_carry @VH@ "F4. MINOR: the parser's name was ambiguous")"
    _artifact
    _run "$BOUND" "$ART"
    _refused "F4. MINOR: the parser's name was ambiguous: wbs-parser.py names 2 tracked paths"
}

@test "#1241 delta-check refuses: an excerpt naming mr.md" {
    S2="$(_carry @VH@ 'F5. MINOR: the MR body named a stale count')"
    _artifact
    _run "$BOUND" "$ART"
    _refused "F5. MINOR: the MR body named a stale count: mentions the issue-directory file mr.md"
}

@test "#1241 delta-check refuses: an item with no tests: or fix files: line" {
    S1="$(_carry @VH@ 'AC5. The tool prints its usage')"
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC5. The tool prints its usage: excerpt is not a whole entry of section 1"
}

@test "#1241 delta-check refuses: no file matches the stored hash" {
    pdc_before_check() { rm -- "$ISSUE_DIR/$PDC_BOUND_REL"; }
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "no report matches the stored hash"
}

# ---- refused: the other rules --------------------------------------------------------

@test "#1241 delta-check refuses: a missing section 4" {
    _artifact
    sed -i '/^## 4\. /,/^$/d' "$ART"
    [ "$(grep -c '^## [0-9]\. ' "$ART")" -eq 4 ]
    _run "$BOUND" "$ART"
    _refused "artifact: missing section 4"
}

@test "#1241 delta-check refuses: an excerpt taken from the other section" {
    S1="$(_carry @VH@ "$F1")"
    _artifact
    _run "$BOUND" "$ART"
    _refused "F1. MAJOR: the tool read a stale listing: excerpt is not a whole entry of section 1"
}

@test "#1241 delta-check refuses: a path deleted at the pin" {
    BLOCK='ok 1 drops'
    S1="$(_carry @VH@ 'AC6. The tool drops a stale file')"
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC6. The tool drops a stale file: tests/gone.bats is not tracked at ${PIN:0:7}"
}

@test "#1241 delta-check refuses: a carry of a carry stamped with the bound report's pinned head" {
    # check-bound-carried.md carried AC1 from @ORIG@; S1 says @VH@, that report's
    # own pinned head.
    _artifact
    _run "$PDC_FIX/check-bound-carried.md" "$ART"
    _refused "AC1. The tool keeps its state: carried from ${VH:0:7}, not 89abcde"
}

@test "#1241 delta-check refuses: a not ok line" {
    BLOCK='not ok 1 keeps its state'
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: no passing line for tests/keep.bats::keeps its state"
}

@test "#1241 delta-check refuses: no line" {
    BLOCK='ok 1 moves'
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: no passing line for tests/keep.bats::keeps its state"
}

@test "#1241 delta-check refuses: no block" {
    BLOCK=""
    _artifact
    _run "$BOUND" "$ART"
    _refused "no Batched carried tests block"
}

@test "#1241 delta-check refuses: a block after the first ### line" {
    BLOCK=""
    S1+=$'\n\nBatched carried tests:\n```\n$ bats tests/keep.bats\nok 1 keeps its state\n```'
    _artifact
    _run "$BOUND" "$ART"
    _refused "no Batched carried tests block"
}

@test "#1241 delta-check refuses: a same-named test failing in a second file" {
    BLOCK=$'ok 1 keeps its state\nnot ok 2 keeps its state'
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: no passing line for tests/keep.bats::keeps its state"
}

@test "#1241 delta-check refuses: another model" {
    MODEL=sonnet
    _artifact
    _run "$BOUND" "$ART"
    _refused "model sonnet is not the bound report's agent-default (preship-verifier)"
}

@test "#1241 delta-check refuses: another carried SHA" {
    S1="$(_carry 0123456789abcdef0123456789abcdef01234567 "$AC1")"
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: carried from 0123456, not ${VH:0:7}"
}

@test "#1241 delta-check refuses: an indented carry line" {
    # AC3's test file is in the change list. The line that carries it is indented:
    # that is still a carry, and it is not in the one form a carry has.
    BLOCK=""
    S1="$(_carry @VH@ 'AC3. The tool moves a file' | sed '2s/^/ /')"
    _artifact
    grep -q '^ carried from @VH@$' "$ART"
    _run "$BOUND" "$ART"
    _refused "AC3. The tool moves a file: no closed excerpt"
}

@test "#1241 delta-check refuses: a status line that claims a carry" {
    # AC3's test file is in the change list, and the item says in its own words
    # that it was carried: the words anywhere on an item's line are a carry.
    BLOCK=""
    S1='### AC3. The tool moves a file'$'\n''PASS: carried from the last full run'$'\n''tests: tests/moves.bats::moves'
    _artifact
    _run "$BOUND" "$ART"
    _refused "AC3. The tool moves a file: no closed excerpt"
}

@test "#1241 delta-check refuses: a carry claimed outside an item" {
    # AC3's test file is in the change list. The claim stands on the line above
    # the item, which is a plain entry: no rule for an item reads that line.
    BLOCK=""
    S1='AC3 carried from 0123456.'$'\n\n'"$(_entry 'AC3. The tool moves a file')"
    _artifact
    [ "$(sed -n 8p "$ART")" = 'AC3 carried from 0123456.' ]
    [ "$(sed -n 10p "$ART")" = '### AC3. The tool moves a file' ]
    _run "$BOUND" "$ART"
    _refused "artifact: line 8 claims a carry outside an item"
}

@test "#1241 delta-check refuses: a section heading with a carry suffix" {
    # The parser's grammar takes the suffix (D5: a delta run has none).
    _artifact
    sed -i 's/^\(## 1\. .*: PASS\)$/\1 (carried from 0123456)/' "$ART"
    grep -q '^## 1\. Acceptance criteria executed: PASS (carried from 0123456)$' "$ART"
    _run "$BOUND" "$ART"
    _refused "artifact: section 1 heading claims a carry"
}

# ---- refused: what it could not read or run -------------------------------------------

@test "#1241 delta-check refuses: a git failure is could not check" {
    # DEVAGENT_GIT prints nothing and exits 3 for ls-tree, and is git otherwise.
    pdc_before_check() {
        printf '%s\n' '#!/usr/bin/env bash' \
            'for a in "$@"; do [ "$a" != ls-tree ] || exit 3; done' \
            'exec git "$@"' > "$DEVAGENT_TMP/gitwrap"
        chmod +x "$DEVAGENT_TMP/gitwrap"
        export DEVAGENT_GIT="$DEVAGENT_TMP/gitwrap"
    }
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: git ls-tree exited 3"
}

@test "#1241 delta-check refuses: a .preship-delta of another version is could not check" {
    pdc_before_check() { sed -i '1s/.*/preship-delta 2/' "$ISSUE_DIR/.preship-delta"; }
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: .preship-delta is not version 1"
}

@test "#1241 delta-check refuses: a .preship-delta cut after its header is could not check" {
    pdc_before_check() {
        head -n 7 "$ISSUE_DIR/.preship-delta" > "$DEVAGENT_TMP/cut"
        mv "$DEVAGENT_TMP/cut" "$ISSUE_DIR/.preship-delta"
    }
    ERR="preship-preflight: delta-check: preship-delta-check: ValueError: .preship-delta's lists do not match its counts"
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: preship-delta-check.py exited 2"
}

# _python3_stub <exit>: a python3 that exits <exit>, printing nothing, when it is
# given the check script, and is the real python3 otherwise.
_python3_stub() {
    local real
    real="$(command -v python3)"
    printf '%s\n' '#!/usr/bin/env bash' \
        "case \" \$* \" in *preship-delta-check.py*) exit $1 ;; esac" \
        "exec '$real' \"\$@\"" > "$DEVAGENT_STUB_BIN/python3"
    chmod +x "$DEVAGENT_STUB_BIN/python3"
}

@test "#1241 delta-check refuses: a check script that cannot run is could not check" {
    pdc_before_check() { _python3_stub 127; }   # the shell's exit with no python3
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: preship-delta-check.py exited 127"
}

@test "#1241 delta-check refuses: a check script that exits 0 and prints no line is could not check" {
    pdc_before_check() { _python3_stub 0; }
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: preship-delta-check.py exited 0"
}

# ---- usage, and the archive ------------------------------------------------------------

@test "#1241 delta-check: no .preship-delta is usage and moves nothing" {
    pdc_before_check() { rm -- "$ISSUE_DIR/.preship-delta"; }
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    [ "$status" -eq 2 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == "preship-preflight: delta-check: no .preship-delta in '$ISSUE_DIR'"* ]] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"
    [ ! -e "$REJ" ]
    [ -z "$(_newlog)" ]
}

@test "#1241 delta-check: an extra argument is usage, and .preship-delta is removed" {
    _run "$BOUND" "$PDC_FIX/check-artifact.md" now
    [ "$status" -eq 2 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == "preship-preflight: delta-check takes no arguments"* ]] || { _show; return 1; }
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
    cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"
    [ ! -e "$REJ" ]
    [ -z "$(_newlog)" ]
}

@test "#1241 delta-check: no preship.md is usage, and .preship-delta is removed" {
    pdc_before_check() { rm -- "$ISSUE_DIR/preship.md"; }
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    [ "$status" -eq 2 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == "preship-preflight: delta-check: no preship.md in '$ISSUE_DIR'"* ]] || { _show; return 1; }
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
    [ ! -e "$REJ" ]
    [ -z "$(_newlog)" ]
}

@test "#1241 delta-check: a taken archive name gets the next number" {
    pdc_before_check() { mkdir -p "$REJ" && echo older > "$REJ/2026-07-09-preship-delta-refused1.md"; }
    BLOCK=""
    _artifact
    _run "$BOUND" "$ART"
    _refused "no Batched carried tests block" 2
    [ "$(cat "$REJ/2026-07-09-preship-delta-refused1.md")" = older ]
    [ "$(find "$REJ" -type f | wc -l)" -eq 2 ]
}

@test "#1241 delta-check: a failed archive move exits 1 and logs nothing" {
    pdc_before_check() { : > "$REJ"; }   # a file where the directory goes
    BLOCK=""
    _artifact
    _run "$BOUND" "$ART"
    [ "$status" -eq 1 ] || { _show; return 1; }
    [ -z "$output" ]
    [ "$stderr" = "preship-preflight: delta-check refused the artifact (no Batched carried tests block) but could not move preship.md into analysis/rejected/; nothing is logged" ] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"
    [ -f "$REJ" ] && [ ! -s "$REJ" ]
    [ -z "$(_newlog)" ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
}

@test "#1241 delta-check: an acceptance that cannot be logged exits 1 and prints nothing" {
    pdc_before_check() { sed -i 's/^## Log.*/## Notes/' "$CL"; }   # log_append needs the section
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    [ "$status" -eq 1 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == *"'## Log' section missing"* ]] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"
    [ ! -e "$REJ" ]
    [ -z "$(_newlog)" ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
}

@test "#1241 delta-check: a refusal that cannot be logged exits 1 and prints nothing" {
    pdc_before_check() { sed -i 's/^## Log.*/## Notes/' "$CL"; }
    BLOCK=""
    _artifact
    _run "$BOUND" "$ART"
    [ "$status" -eq 1 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == *"'## Log' section missing"* ]] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$REJ/2026-07-09-preship-delta-refused1.md"
    [ ! -e "$ISSUE_DIR/preship.md" ]
    [ -z "$(_newlog)" ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
}

# ---- the gate is unchanged -------------------------------------------------------------

@test "#1241 record still refuses a moved HEAD after an accepted delta-check" {
    _run "$BOUND" "$PDC_FIX/check-artifact.md"
    _accepted 1/2 1/1
    run pdc_pvh verdict
    [ "$output" = "verdict pass $PIN" ]
    ( cd "$SOURCE_DIR" && echo later > src/later.sh && git add src/later.sh && git commit -q -m later )
    local now
    now="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    run pdc_pvh record
    [ "$status" -ne 0 ]
    [[ "$output" == *"preship-verified-head: HEAD moved during preship (${PIN:0:7} "*" ${now:0:7}); nothing recorded"* ]]
    [ "$(_state verified_head)" = "$VH" ]
    [ "$(_state verified_by)" = preship ]
    [ "$(_state preship_pin_head)" = "$PIN" ]
}
