# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034,SC2154  # printf formats hold literal backticks and $; the variables are read by the bats files that load this helper; $status, $output and $stderr are set by bats `run`
# tests/helpers/preship-delta-check-legs.bash - setup and helpers shared by the three test
# files of `preship-preflight.sh delta-check` (#1241, #1324), the post-check of a delta-mode
# preship run, split so CI can place them on different shards (as #1323 split
# preship-delta.bats). Load it after helpers/common and helpers/preship-delta-check.
#   tests/preship-delta-check.bats        accepted, and #1241's Post-check refusals criterion
#   tests/preship-delta-check-rules.bats  the refusals of the other rules
#   tests/preship-delta-check-exits.bats  could not check, usage, the archive, the record gate
#
# delta-check accepts the artifact (logs and prints `delta carried <c>/<n> criteria,
# <f>/<m> findings`, exit 0) or refuses it (moves it to analysis/rejected/, logs `mode full
# (delta-check: <reason>)`, prints `delta-check: refused: <reason>`, exit 3); every exit of
# its branch removes .preship-delta. Every leg goes through pdc_run, which runs the real steps in the
# command's order. The bound reports and the two accepted artifacts are fixture files; a
# refusal leg writes its artifact from the frame in _artifact, so the leg shows the one
# part that is refused beside its reason.

# #338: every loaded setup layer sources the hermetic-env guard (pins / git config / TZ / locale).
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hermetic-env.bash"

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
