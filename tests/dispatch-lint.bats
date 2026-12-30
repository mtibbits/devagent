#!/usr/bin/env bats
# #360 dispatch-lint.sh — the dispatched-checker report gate.
bats_require_minimum_version 1.5.0   # run --separate-stderr (#929)
load 'lib/bats-helpers'

setup() { setup_tmp_devagent_home; D="$BATS_TEST_TMPDIR"; }
teardown() { teardown_tmp_devagent_home; }

LINT() { "$PLUGIN_ROOT/scripts/dispatch-lint.sh" "$@"; }

# A well-formed report body (≥5 non-empty lines beyond the 2-line header).
_body() { printf '# Report\n## Section\n- point one\n- point two\n- point three\n- point four\n'; }

@test "dispatch-lint: garbled report (no header, #315 shape) → FAIL (#360)" {
    printf 'the previous response returned some prose\nwith no tool uses at all\n' > "$D/a.md"
    run LINT "$D/a.md" inline
    [ "$status" -ne 0 ]
    [[ "$output" == *"line 1"* ]]
}

@test "dispatch-lint: valid inline report → PASS (#360)" {
    { echo 'context: inline'; echo 'model: inherit (session opus)'; _body; } > "$D/a.md"
    run LINT "$D/a.md" inline
    [ "$status" -eq 0 ]
}

@test "dispatch-lint: expected-context mismatch → FAIL (#360)" {
    { echo 'context: inline'; echo 'model: opus'; _body; } > "$D/a.md"
    run LINT "$D/a.md" subagent
    [ "$status" -ne 0 ]
    [[ "$output" == *"context: subagent"* ]]
}

@test "dispatch-lint: tolerant model grammar admits real forms (#360)" {
    # These are the exact shapes real artifacts write — a strict list would reject them.
    for ml in 'model: opus (per-issue checking floor)' \
              'model: fable (per-issue checking marker — binning)' \
              'model: inherit (fallback from opus)' \
              'model: sonnet'; do
        { echo 'context: subagent'; echo "$ml"; _body; } > "$D/a.md"
        run LINT "$D/a.md" subagent
        [ "$status" -eq 0 ] || { echo "rejected: $ml -- $output" >&2; false; }
    done
}

@test "dispatch-lint: bad model line → FAIL (#360)" {
    { echo 'context: inline'; echo 'MODEL WAS opus'; _body; } > "$D/a.md"
    run LINT "$D/a.md" inline
    [ "$status" -ne 0 ]
    [[ "$output" == *"line 2"* ]]
}

@test "dispatch-lint: too-short body → FAIL (#360)" {
    { echo 'context: inline'; echo 'model: opus'; echo 'only one line'; } > "$D/a.md"
    run LINT "$D/a.md" inline
    [ "$status" -ne 0 ]
    [[ "$output" == *"body"* ]]
}

@test "dispatch-lint: --class review needs its count line; a Verdict line alone is rejected (#360, #930)" {
    { echo 'context: subagent'; echo 'model: opus'; _body; } > "$D/noverdict.md"
    run LINT "$D/noverdict.md" subagent --class review --kind full
    [ "$status" -eq 1 ]
    [[ "$output" == *"count line"* ]]

    { echo 'context: subagent'; echo 'model: opus'; _body; echo 'Verdict: SHIP-WITH-NITS'; } > "$D/verdict.md"
    run LINT "$D/verdict.md" subagent --class review --kind full
    [ "$status" -eq 1 ]
    [[ "$output" == *"count line"* ]]
}

@test "dispatch-lint: accepts the house verdict shapes redmr/review actually emit (#405)" {
    # redmr's mandated Summary count line (no SHIP token) — the 41/79 false-FAIL class.
    { echo 'context: subagent'; echo 'model: inherit'; _body
      echo '## Summary'; echo '0 blocking, 0 major, 1 minor, 3 info'; } > "$D/redmr-count.md"
    run LINT "$D/redmr-count.md" subagent --class redmr --kind full
    [ "$status" -eq 0 ]

    # review's "## Blocking" section header alone no longer passes (#930): the
    # review class requires its count line.
    { echo 'context: subagent'; echo 'model: opus'; _body
      echo '## Blocking'; echo 'None.'; } > "$D/review-blocking.md"
    run LINT "$D/review-blocking.md" subagent --class review --kind full
    [ "$status" -eq 1 ]

    # A body with NONE of the four verdict signals still FAILs (guard the guard).
    { echo 'context: subagent'; echo 'model: opus'; _body; } > "$D/nosignal.md"
    run LINT "$D/nosignal.md" subagent --class redmr --kind full
    [ "$status" -eq 1 ]

    # The '## Blocking' accept must NOT be triggered by redmr's bracketed finding
    # header alone — a bracketed-only body with no count line still FAILs.
    { echo 'context: subagent'; echo 'model: inherit'; _body
      echo '### [BLOCKING] something'; } > "$D/bracketed.md"
    run LINT "$D/bracketed.md" subagent --class redmr --kind full
    [ "$status" -eq 1 ]
}

@test "dispatch-lint: unreadable/absent artifact → FAIL (fail-closed) (#360)" {
    run LINT "$D/does-not-exist.md" inline
    [ "$status" -ne 0 ]
    [[ "$output" == *"missing or unreadable"* ]]
}

@test "dispatch-lint: empty artifact → FAIL (#360)" {
    : > "$D/empty.md"
    run LINT "$D/empty.md" inline
    [ "$status" -ne 0 ]
    [[ "$output" == *"empty"* ]]
}

@test "dispatch-lint: model grammar admits the agent-default provenance form (#458)" {
    # #458/#527 bind steps 5/16/17 to dedicated agents whose pinned model is the
    # tier of last resort. A fresh-install project (config.toml.skel ships step_models
    # commented out) resolves NO tier, so the wrapper stamps this exact token —
    # the real artifact header, fed through the real linter (register #232:
    # two components that must agree are tested with the produced artifact).
    for ml in 'model: agent-default (preship-verifier)' \
              'model: agent-default (redteam-reviewer)' \
              'model: agent-default (plan-improver)'; do
        { echo 'context: subagent'; echo "$ml"; _body; } > "$D/a.md"
        run LINT "$D/a.md" subagent
        [ "$status" -eq 0 ] || { echo "rejected: $ml -- $output" >&2; false; }
    done
}

@test "dispatch-lint: agent-default header passes the preship/redmr class gates (#458)" {
    # Both classes, because the wrapper writes this header on BOTH bound steps.
    { echo 'context: subagent'; echo 'model: agent-default (preship-verifier)'; _body
      echo 'Verdict: PASS'; } > "$D/preship.md"
    run LINT "$D/preship.md" subagent --class preship
    [ "$status" -eq 0 ] || { echo "preship class rejected -- $output" >&2; false; }

    { echo 'context: subagent'; echo 'model: agent-default (redteam-reviewer)'; _body
      echo '## Summary'; echo '0 blocking, 0 major, 1 minor, 3 info'; } > "$D/redmr.md"
    run LINT "$D/redmr.md" subagent --class redmr --kind full
    [ "$status" -eq 0 ] || { echo "redmr class rejected -- $output" >&2; false; }
}

@test "dispatch-lint: a hyphen-only or malformed model token still FAILs (#458)" {
    # The widened class must not degenerate into "anything goes": the grammar
    # still requires a leading letter and rejects junk.
    for ml in 'model: -leading-hyphen' \
              'model: Agent-Default' \
              'model: agent default' \
              'model: opus-' \
              'model: agent-'; do
        { echo 'context: subagent'; echo "$ml"; _body; } > "$D/a.md"
        run LINT "$D/a.md" subagent
        [ "$status" -ne 0 ] || { echo "wrongly accepted: $ml" >&2; false; }
    done
}

@test "dispatch-lint: model grammar admits the rc-2 inherit-escape provenance (#458)" {
    # The #291 escape hatch (marker 'inherit' → step-model.sh rc 2) stamps this
    # form. It shipped missing from the header enumeration once (review MAJOR-1)
    # precisely because nothing fed it through the linter, the way agent-default
    # was. Real header, real linter, both bound classes (register #232).
    { echo 'context: subagent'; echo 'model: inherit (per-issue)'; _body; } > "$D/a.md"
    run LINT "$D/a.md" subagent
    [ "$status" -eq 0 ] || { echo "plain rejected -- $output" >&2; false; }

    { echo 'context: subagent'; echo 'model: inherit (per-issue)'; _body
      echo 'Verdict: PASS'; } > "$D/p.md"
    run LINT "$D/p.md" subagent --class preship
    [ "$status" -eq 0 ] || { echo "preship class rejected -- $output" >&2; false; }

    { echo 'context: subagent'; echo 'model: inherit (per-issue)'; _body
      echo '## Summary'; echo '0 blocking, 0 major, 0 minor, 0 info'; } > "$D/r.md"
    run LINT "$D/r.md" subagent --class redmr --kind full
    [ "$status" -eq 0 ] || { echo "redmr class rejected -- $output" >&2; false; }
}

# ---- #598, #930: the review wrapper's Report contract (commands/review.md) is
# pasted into the dispatched reviewer's prompt, so a reviewer that copies its
# example count line must pass this lint. The test feeds the block's one example
# line through the real dispatch-lint.sh --class review, so a drift between the
# block and the lint reddens here (register: Issue-232, two parts agree on one
# format). The block is found by its heading line, once in review.md.
@test "review.md's Report contract example passes the real lint, once (#598, #930)" {
    local review="$PLUGIN_ROOT/commands/review.md" n block ex
    n="$(grep -c '^ *## Report contract (devAgent)' "$review")"
    [ "$n" -eq 1 ] || { echo "review.md states the Report contract $n times (want 1)" >&2; false; }
    # The block runs from its heading to the closing fence.
    # The backticks below are literal markdown fence markup, not an expansion.
    # shellcheck disable=SC2016
    block="$(sed -n '/^ *## Report contract (devAgent)/,/^ *```$/p' "$review" | sed -E 's/^ +//')"
    if grep -q '^$' <<<"$block"; then echo "the contract block holds a blank line" >&2; false; fi
    ex="$(grep -E '^[0-9]{1,4} blocking(, .*)?$' <<<"$block" || true)"
    [ -n "$ex" ] && [ "$(wc -l <<<"$ex")" -eq 1 ] \
        || { echo "the contract block needs exactly one example count line, got: [$ex]" >&2; false; }
    grep -qF 'dispatch-lint.sh --class review' <<<"$block" || { echo "the block does not name the lint" >&2; false; }
    grep -qF 'Critical' <<<"$block" || { echo "the block does not count Critical findings as blocking" >&2; false; }
    { echo 'context: subagent'; echo 'model: fable'; _body; echo "$ex"; } > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class review --kind full
    [ "$status" -eq 0 ] || { echo "the example line [$ex] fails the lint: $stderr" >&2; false; }
    [[ "$output" == blocking=* ]]
}

# _routes <label> <region>: the region names the Report contract and routes it
# into the prompt. Each failure names its region; the #598 mutation matrix keys
# on these messages.
_routes() {
    grep -qi 'report contract' <<<"$2" || { echo "$1 carries no Report contract" >&2; return 1; }
    grep -qi 'prompt' <<<"$2" || { echo "$1 does not route the contract into the prompt" >&2; return 1; }
}

@test "every review dispatch (both paths and the 5a retry) routes the Report contract into the prompt (#598)" {
    local review="$PLUGIN_ROOT/commands/review.md" sp fb rt
    # Each region is bounded by markers: the invoke line, the Fallback label and
    # the nudge line (all pinned by tests/cmd_wrappers.bats), then item 5a's
    # label and item 6's number.
    # The backticks below are literal markdown code markup, not an expansion.
    # shellcheck disable=SC2016
    sp="$(sed -n '/Invoke `superpowers:requesting-code-review` with the diff scope/,/Fallback (superpowers absent)/p' "$review")"
    fb="$(sed -n '/Fallback (superpowers absent)/,/recommended: claude plugin install/p' "$review")"
    rt="$(sed -n '/^5a\. \*\*Report validation/,/^6\. /p' "$review")"
    [ -n "$sp" ] && [ -n "$fb" ] && [ -n "$rt" ] \
        || { echo "could not bound the three dispatch regions in $review" >&2; false; }
    _routes "superpowers path" "$sp"
    _routes "fallback path" "$fb"
    _routes "5a retry" "$rt"
}

# ---- #929: --class improve (F5, the count line) and --kind recheck (F6, the
# ledger). On PASS the class prints bugs=<B> on stdout; on a reject or a usage
# error stdout is empty. A reject exits 1, a usage error 2.

# _items <n> <word>: n top-level list items.
_items() { local i; for ((i = 1; i <= $1; i++)); do printf -- '- %s %s: Task 2 breaks here\n' "$2" "$i"; done; }

# _imp <ctx> <count line> <bugs listed> [<line after Summary>...]: an improve report.
# REG replaces its pothole register line (#1355); REG=none leaves it out, as in
# a re-check's report and in one adopted before the line existed.
_imp() {
    local ctx="$1" count="$2" nb="$3" reg="${REG-Pothole register: read whole, 3 entries}"; shift 3
    printf 'context: %s\nmodel: fable (per-issue)\n\n# Improve findings — 2026-12-14\n\n## Summary\n%s\n' "$ctx" "$count"
    if [ "$reg" != none ]; then printf '%s\n' "$reg"; fi
    echo
    if [ "$#" -gt 0 ]; then printf '%s\n' "$@"; echo; fi
    echo '### Bugs'; _items "$nb" bug; echo
    echo '### Unintended side effects'; _items 2 effect; echo
    echo '### Ambiguities'; _items 1 question
}

_rej() {  # the last run --separate-stderr rejected: exit 1, nothing on stdout
    [ "$status" -eq 1 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
    [ -z "$output" ] || { echo "out=$output" >&2; return 1; }
}

@test "class improve: a report with its count line passes in either context and prints bugs=B (#929)" {
    local ctx
    for ctx in subagent inline; do
        _imp "$ctx" '14 bugs, 2 side-effects, 1 ambiguity' 14 > "$D/r.md"
        run --separate-stderr LINT "$D/r.md" "$ctx" --class improve --kind full
        [ "$status" -eq 0 ] || { echo "$ctx: rc=$status err=$stderr" >&2; false; }
        [ "$output" = "bugs=14" ]
    done
    _imp subagent '1 bug, 1 side-effect, 1 ambiguity' 1 > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    [ "$status" -eq 0 ]
    [ "$output" = "bugs=1" ]
    _imp subagent '0 bugs, 2 side-effects, 3 ambiguities' 0 > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    [ "$status" -eq 0 ]
    [ "$output" = "bugs=0" ]
}

@test "class improve: no count line, two, or one outside Summary is rejected and prints nothing (#929)" {
    _imp subagent 'Fourteen bugs found' 14 > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    _rej
    _imp subagent '2 bugs, 2 side-effects, 1 ambiguity' 2 '2 bugs, 2 side-effects, 1 ambiguity' > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    _rej
    { _imp subagent 'see below' 2; echo; echo '2 bugs, 2 side-effects, 1 ambiguity'; } > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    _rej
    { _imp subagent '2 bugs, 2 side-effects, 1 ambiguity' 2; echo '## Summary'; echo '3 bugs, 0 side-effects, 0 ambiguities'; } > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    _rej
}

@test "class improve: a count/list mismatch is rejected (#929)" {
    _imp subagent '11 bugs, 2 side-effects, 1 ambiguity' 10 > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    _rej
    [[ "$stderr" == *"### Bugs"* ]]
    # Indented continuation lines and nested items are not top-level items.
    { _imp subagent '2 bugs, 2 side-effects, 1 ambiguity' 2; } | sed 's/^- bug 1: Task 2 breaks here$/&\n  - a nested point\n  more of bug 1/' > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "bugs=2" ]
}

@test "class improve: a count line quoted inside a fence passes (#929)" {
    { _imp subagent '2 bugs, 2 side-effects, 1 ambiguity' 2; printf '%s\n' '' '```' '9 bugs, 0 side-effects, 0 ambiguities' '```'; } > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "bugs=2" ]
}

@test "class improve: a trailing space rejects, a CR is stripped (#929)" {
    _imp subagent '2 bugs, 2 side-effects, 1 ambiguity ' 2 > "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    _rej
    _imp subagent '2 bugs, 2 side-effects, 1 ambiguity' 2 | sed 's/$/\r/' > "$D/r.md"
    sed -i '1,2s/\r$//' "$D/r.md"
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "bugs=2" ]
}

@test "class improve: --kind is mandatory, recheck needs --prev, a misspelt flag or class is refused; usage errors exit 2 with empty stdout (#929)" {
    _imp subagent '2 bugs, 2 side-effects, 1 ambiguity' 2 > "$D/r.md"
    local -a legs=(
        "--class improve"
        "--class improve --kind recheck"
        "--class improve --kind bogus"
        "--class improve --kind full --prev"
        "--clas improve --kind full"
        "--class imrpove --kind full"
        "--class review --prev $D/r.md"
        "--kind full"
        "--class improve --kind recheck --prev $D/absent.md"
        "--class"
    )
    local leg
    for leg in "${legs[@]}"; do
        # shellcheck disable=SC2086  # the leg's words
        run --separate-stderr LINT "$D/r.md" subagent $leg
        [ "$status" -eq 2 ] || { echo "[$leg]: rc=$status err=$stderr" >&2; false; }
        [ -z "$output" ] || { echo "[$leg]: out=$output" >&2; false; }
    done
}

# _prev <B>: a previous full report with B bugs, at $D/prev.md.
_prev() { REG=none _imp subagent "$1 bugs, 1 side-effect, 1 ambiguity" "$1" > "$D/prev.md"; }

# _re <count line> <bugs listed> <ledger line>...: a re-check report at $D/r.md.
_re() {
    local count="$1" nb="$2"; shift 2
    REG=none _imp subagent "$count" "$nb" '## Previous bugs' "$@" > "$D/r.md"
}

_recheck() { run --separate-stderr LINT "$D/r.md" subagent --class improve --kind recheck --prev "$D/prev.md"; }

@test "recheck: a complete ledger passes and B is open plus new (#929)" {
    _prev 3
    _re '2 bugs, 0 side-effects, 0 ambiguities' 2 \
        '- P1: resolved - Task 2 now bounds the copy' \
        '- P2: open - the test still asserts nothing' \
        '- P3: resolved' \
        '- N1: new - the rewritten Task 4 drops the nul terminator'
    _recheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "bugs=2" ]
    # No new bug: no N line.
    _re '0 bugs, 0 side-effects, 0 ambiguities' 0 '- P1: resolved' '- P2: resolved' '- P3: resolved'
    _recheck
    [ "$status" -eq 0 ]
    [ "$output" = "bugs=0" ]
}

@test "recheck: a previous bug left out or listed twice, an unknown state, a gap in the N ids, or a count that is not open plus new is rejected (#929)" {
    _prev 2
    _re '1 bug, 0 side-effects, 0 ambiguities' 1 '- P1: open'
    _recheck; _rej                                                     # P2 left out
    _re '1 bug, 0 side-effects, 0 ambiguities' 1 '- P1: open' '- P2: resolved' '- P2: resolved'
    _recheck; _rej                                                     # P2 twice
    _re '1 bug, 0 side-effects, 0 ambiguities' 1 '- P1: open' '- P2: fixed'
    _recheck; _rej                                                     # unknown state
    _re '2 bugs, 0 side-effects, 0 ambiguities' 2 '- P1: resolved' '- P2: resolved' '- N1: new' '- N3: new'
    _recheck; _rej                                                     # a gap in the N ids
    _re '2 bugs, 0 side-effects, 0 ambiguities' 2 '- P1: open' '- P2: resolved' '- N1: new' '- N2: new'
    _recheck; _rej                                                     # 2 is not 1 open + 2 new
    _re '0 bugs, 0 side-effects, 0 ambiguities' 0 '- P1: resolved' '- P2: resolved' '- P3: resolved'
    _recheck; _rej                                                     # P3 is not a previous bug
    _re '0 bugs, 0 side-effects, 0 ambiguities' 0 '- P1: resolved' 'and P2 too'
    _recheck; _rej                                                     # a line that is no ledger line
    # The ledger must follow Summary directly.
    { REG=none _imp subagent '0 bugs, 0 side-effects, 0 ambiguities' 0; printf '%s\n' '' '## Previous bugs' '- P1: resolved' '- P2: resolved'; } > "$D/r.md"
    _recheck; _rej
}

@test "recheck: a previous report without its count line is rejected (#929)" {
    REG=none _imp subagent 'no count here' 2 > "$D/prev.md"
    _re '0 bugs, 0 side-effects, 0 ambiguities' 0 '- P1: resolved' '- P2: resolved'
    _recheck; _rej
    [[ "$stderr" == *prev* ]]
}

# ---- #1355: the pothole register line of a first-run improve report.

WHOLE='Pothole register: read whole, 3 entries'
PART='Pothole register: not read whole: the Read was refused'
MATCH='Pothole register: matched, 41 of 477 entries, every page returned, sha256 0123456789ab'
TWO='2 bugs, 2 side-effects, 1 ambiguity'

_full() { run --separate-stderr LINT "$D/r.md" subagent --class improve --kind full "$@"; }

# _regrej <leg>: the last run rejected the report for its register line.
_regrej() {
    _rej || { echo "leg: $1" >&2; return 1; }
    [[ "$stderr" == *"pothole register line"* ]] || { echo "leg: $1 err=$stderr" >&2; return 1; }
}

# _pass <stdout>: the last run passed and printed exactly <stdout>.
_pass() {
    [ "$status" -eq 0 ] && [ "$output" = "$1" ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
}

@test "class improve: a first-run report with no register line is rejected (#1355)" {
    local ctx
    for ctx in subagent inline; do
        REG=none _imp "$ctx" "$TWO" 2 > "$D/r.md"
        run --separate-stderr LINT "$D/r.md" "$ctx" --class improve --kind full
        _regrej "$ctx"
        # The reject text is the re-dispatch's nudge: it holds every form.
        [[ "$stderr" == *"'Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>'"* ]]
        [[ "$stderr" == *"'Pothole register: read whole, <N> entries'"* ]]
        [[ "$stderr" == *"'Pothole register: not read whole: <reason>'"* ]]
        [[ "$stderr" == *"outside any code fence"* ]]
    done
}

@test "class improve: two register lines are rejected (#1355)" {
    REG="$WHOLE"$'\n'"$WHOLE" _imp subagent "$TWO" 2 > "$D/r.md"
    _full; _regrej whole+whole
    REG="$WHOLE"$'\n'"$PART" _imp subagent "$TWO" 2 > "$D/r.md"
    _full; _regrej whole+partial
    REG="$MATCH"$'\n'"$WHOLE" _imp subagent "$TWO" 2 > "$D/r.md"
    _full; _regrej matched+whole
    REG="$MATCH"$'\n'"$PART" _imp subagent "$TWO" 2 > "$D/r.md"
    _full; _regrej matched+partial
}

@test "class improve: a register line outside ## Summary is rejected (#1355)" {
    REG=none _imp subagent "$TWO" 2 | sed "s/^### Bugs\$/&\n$WHOLE/" > "$D/r.md"
    grep -qxF "$WHOLE" "$D/r.md"
    _full; _regrej 'outside only'
    _imp subagent "$TWO" 2 | sed "s/^### Bugs\$/&\n$WHOLE/" > "$D/r.md"
    [ "$(grep -cxF "$WHOLE" "$D/r.md")" -eq 2 ]
    _full; _regrej 'inside and outside'
}

@test "class improve: a near-miss of the register line in ## Summary is rejected (#1355)" {
    local reg
    local -a legs=(
        'Pothole register: read whole, 3 entries.'
        'Pothole register: read whole, 0 entries'
        'Pothole register: read whole, <N> entries'
        'Pothole register: not read whole: <reason>'
        'Pothole register: not read whole: <reason>  '
        'Pothole register: not read whole: the matcher failed twice: <reason>'
        'Pothole register: not read whole: '
        'Pothole register: not read whole:'
        "- $WHOLE"
        "**$WHOLE**"
        'pothole register: read whole, 3 entries'
        "$WHOLE"$'\n''Pothole register: resolved with 3 layers'
    )
    for reg in "${legs[@]}"; do
        REG="$reg" _imp subagent "$TWO" 2 > "$D/r.md"
        _full; _regrej "$reg"
    done
    # The last leg is found as two claims, one of them valid.
    [[ "$stderr" == *'(found 2 inside, 1 in one of the three forms, 0 outside)'* ]]
}

@test "class improve: the read-whole form passes and prints bugs=B only (#1355)" {
    REG='Pothole register: read whole, 477 entries' _imp subagent "$TWO" 2 > "$D/r.md"
    _full; _pass 'bugs=2'
    sed -i '3,$s/$/\r/' "$D/r.md"
    _full; _pass 'bugs=2'
    # Trailing blanks (Markdown's line break) do not cost a second whole read.
    REG="$WHOLE  " _imp subagent "$TWO" 2 > "$D/r.md"
    _full; _pass 'bugs=2'
}

@test "class improve: the not-read-whole form passes and prints register=partial (#1355)" {
    REG="$PART" _imp subagent "$TWO" 2 > "$D/r.md"
    _full; _pass 'bugs=2 register=partial'
    _full --adopted; _pass 'bugs=2 register=partial'
    # A quoted tool error starts with "<"; only the unfilled placeholder is no reason.
    local reason
    for reason in '<tool_use_error>File content exceeds the limit</tool_use_error>' 'the matcher failed twice: wrong-code' 'x'; do
        REG="Pothole register: not read whole: $reason" _imp subagent "$TWO" 2 > "$D/r.md"
        _full; _pass 'bugs=2 register=partial' || { echo "leg: $reason" >&2; false; }
    done
}

@test "class improve: the matched form passes and prints bugs=B only (#1358)" {
    local reg
    for reg in "$MATCH" "$MATCH  " "${MATCH/41 of 477/0 of 477}" "${MATCH/41 of 477/477 of 477}" "${MATCH/41 of 477/9 of 10}"; do
        REG="$reg" _imp subagent "$TWO" 2 > "$D/r.md"
        _full; _pass 'bugs=2' || { echo "leg: $reg" >&2; false; }
    done
}

@test "class improve: a near-miss of the matched form is rejected (#1358)" {
    local reg
    local -a legs=(
        "${MATCH}c"                              # 13 digits
        "${MATCH%b}"                             # 11
        "${MATCH/0123456789ab/0123456789AB}"
        "${MATCH%, sha256*}"
        "${MATCH/41 of 477/478 of 477}"
        "${MATCH/41 of 477/10 of 9}"
        "${MATCH/41 of 477/041 of 477}"
        "${MATCH/41 of 477/0 of 0}"
        "${MATCH/every page/each page}"
        "$MATCH."
        "- $MATCH"
        'Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>'
    )
    for reg in "${legs[@]}"; do
        REG="$reg" _imp subagent "$TWO" 2 > "$D/r.md"
        _full; _regrej "$reg"
    done
}

@test "class improve: a register line inside a fence, and one quoted in a bug bullet, do not count (#1355)" {
    local fenced=$'```\n'"$PART"$'\n```' reg
    # With the report's own line they add nothing; without it they are no line.
    REG="$WHOLE"$'\n'"$fenced" _imp subagent "$TWO" 2 > "$D/r.md"
    _full; _pass 'bugs=2'
    REG="$fenced" _imp subagent "$TWO" 2 > "$D/r.md"
    _full; _regrej 'fence only'
    for reg in "$WHOLE" none; do
        REG="$reg" _imp subagent "$TWO" 2 | sed "s/^- bug 1: .*/- $PART/" > "$D/r.md"
        grep -qxF -- "- $PART" "$D/r.md"
        _full
        if [ "$reg" = none ]; then _regrej 'bullet only'; else _pass 'bugs=2'; fi
    done
}

@test "recheck: no register line is needed, in the report or in its --prev report (#1355)" {
    _prev 2
    _re '1 bug, 0 side-effects, 0 ambiguities' 1 '- P1: open' '- P2: resolved'
    run grep -ci 'pothole register' "$D/prev.md" "$D/r.md"
    [ "$status" -eq 1 ]
    _recheck; _pass 'bugs=1'
    run --separate-stderr LINT "$D/r.md" subagent --class improve --kind recheck --prev "$D/prev.md" --adopted
    _pass 'bugs=1'
    # A previous first run that has the line, in either form, changes nothing.
    REG="$PART" _imp subagent "$TWO" 2 > "$D/prev.md"
    _recheck; _pass 'bugs=1'
}

@test "class improve: --adopted accepts a report without the line and still prints its bug count (#1355)" {
    REG=none _imp subagent '14 bugs, 2 side-effects, 1 ambiguity' 14 > "$D/r.md"
    _full --adopted; _pass 'bugs=14'
    _full; _regrej 'without the flag'
}

@test "class improve: --adopted keeps every other check (#1355)" {
    REG=none _imp subagent '11 bugs, 2 side-effects, 1 ambiguity' 10 > "$D/r.md"
    _full --adopted; _rej
    [[ "$stderr" == *"### Bugs"* ]]
}

@test "class improve: --adopted with another class or none, or with a value, is a usage error (#1355)" {
    _imp subagent "$TWO" 2 > "$D/r.md"
    local leg
    for leg in '--class review --kind full' '--class redmr --kind full' '--class preship' ''; do
        # shellcheck disable=SC2086  # the leg's words
        run --separate-stderr LINT "$D/r.md" subagent $leg --adopted
        [ "$status" -eq 2 ] || { echo "[$leg]: rc=$status err=$stderr" >&2; false; }
        [ -z "$output" ]
        [[ "$stderr" == *'--adopted is for --class improve only'* ]]
    done
    _full --adopted=x
    [ "$status" -eq 2 ]
    [ -z "$output" ]
}

# ---- #930: --class review (the count line) and --kind recheck (the ledger of
# the previous report's blocking findings). On PASS it prints blocking=<B>.

# _rev <ctx> <line>...: a review report; the lines follow its Strengths section.
_rev() {
    local ctx="$1"; shift
    printf 'context: %s\nmodel: fable (per-issue)\n\n# Code review: Issue-930\n\n## Strengths\n- the lint keeps its exits\n\n' "$ctx"
    if [ "$#" -gt 0 ]; then printf '%s\n' "$@"; fi
    printf '\n### Important\n- a message names the wrong flag\n\n### Minor\n- a comment typo\n'
}

_rcheck() { run --separate-stderr LINT "$D/r.md" subagent --class review --kind full; }

@test "class review: one count line passes in either context and prints blocking=B (#930)" {
    local ctx
    for ctx in subagent inline; do
        _rev "$ctx" '## Summary' '1 blocking, 2 important, 3 minor' > "$D/r.md"
        run --separate-stderr LINT "$D/r.md" "$ctx" --class review --kind full
        [ "$status" -eq 0 ] || { echo "$ctx: rc=$status err=$stderr" >&2; false; }
        [ "$output" = "blocking=1" ]
    done
    _rev subagent '0 blocking' > "$D/r.md"
    _rcheck
    [ "$status" -eq 0 ]
    [ "$output" = "blocking=0" ]
    # CRLF line ends are stripped.
    _rev subagent '12 blocking, 0 important' | sed 's/$/\r/' > "$D/r.md"
    sed -i '1,2s/\r$//' "$D/r.md"
    _rcheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=12" ]
    # A second count line quoted inside a fence is not a count line.
    _rev subagent '2 blocking, 1 minor' '' '```text' '9 blocking, 0 important' '```' > "$D/r.md"
    _rcheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=2" ]
}

@test "class review: a ## Blocking header, a Verdict line or a PASS token without a count line is rejected (#930)" {
    local -a shapes=('## Blocking|None.' 'Verdict: SHIP' 'PASS: nothing blocks' '1 blocking finding below' '12345 blocking')
    local s
    for s in "${shapes[@]}"; do
        _rev subagent "${s%%|*}" "${s#*|}" > "$D/r.md"
        _rcheck
        _rej || { echo "shape [$s]" >&2; false; }
        [[ "$stderr" == *"count line"* ]]
    done
}

@test "class review: two count lines are rejected, stdout empty (#930)" {
    _rev subagent '## Summary' '1 blocking, 2 important' '' '## Totals' '1 blocking' > "$D/r.md"
    _rcheck
    _rej
    [[ "$stderr" == *"found 2"* ]]
}

@test "class review: --kind is mandatory, recheck needs --prev; usage exits 2 with empty stdout (#930)" {
    _rev subagent '0 blocking' > "$D/r.md"
    local -a legs=(
        "--class review"
        "--class review --kind recheck"
        "--class review --kind bogus"
        "--class review --kind full --prev $D/r.md"
        "--class review --prev $D/r.md"
        "--class review --kind recheck --prev $D/absent.md"
    )
    local leg
    for leg in "${legs[@]}"; do
        # shellcheck disable=SC2086  # the leg's words
        run --separate-stderr LINT "$D/r.md" subagent $leg
        [ "$status" -eq 2 ] || { echo "[$leg]: rc=$status err=$stderr" >&2; false; }
        [ -z "$output" ] || { echo "[$leg]: out=$output" >&2; false; }
    done
}

# _rprev <B>: a previous full review report with B blocking findings.
_rprev() { _rev subagent "$1 blocking, 1 important" > "$D/prev.md"; }
# _rre <count line> <ledger line>...: a review re-check report at $D/r.md.
_rre() { local c="$1"; shift; _rev subagent '## Summary' "$c" '' '## Previous findings' "$@" > "$D/r.md"; }
_rrecheck() { run --separate-stderr LINT "$D/r.md" subagent --class review --kind recheck --prev "$D/prev.md"; }

@test "recheck review: every previous blocking finding is resolved or open, once; a missing or doubled one, a gap in N, or a count that is not open plus new is rejected (#930)" {
    _rprev 2
    _rre '2 blocking, 1 important' '- P1: resolved by 1a2b3c4' '- P2: open - the guard is still unquoted' '- N1: new - the fix drops a quote'
    _rrecheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=2" ]
    _rre '0 blocking' '- P1: resolved' '- P2: resolved by answer 03'
    _rrecheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=0" ]
    _rre '1 blocking' '- P1: open'
    _rrecheck; _rej                                                     # P2 left out
    _rre '1 blocking' '- P1: open' '- P2: resolved' '- P2: resolved'
    _rrecheck; _rej                                                     # P2 twice
    _rre '1 blocking' '- P1: open' '- P2: fixed'
    _rrecheck; _rej                                                     # unknown state
    _rre '2 blocking' '- P1: resolved' '- P2: resolved' '- N1: new' '- N3: new'
    _rrecheck; _rej                                                     # a gap in the N ids
    _rre '2 blocking' '- P1: open' '- P2: resolved' '- N1: new' '- N2: new'
    _rrecheck; _rej                                                     # 2 is not 1 open + 2 new
    _rre '0 blocking' '- P1: resolved' '- P2: resolved' '- P3: resolved'
    _rrecheck; _rej                                                     # P3 is not a previous finding
    _rre '0 blocking' '- P1: resolved' 'and P2 too'
    _rrecheck; _rej                                                     # a line that is no ledger line
    _rev subagent '0 blocking' > "$D/r.md"
    _rrecheck; _rej                                                     # no ledger at all
    [[ "$stderr" == *"## Previous findings"* ]]
    _rev subagent '0 blocking' '## Previous findings' '- P1: resolved' '- P2: resolved' '## Previous findings' '- P1: resolved' > "$D/r.md"
    _rrecheck; _rej                                                     # two ledgers
}

@test "class review: a ledger N line is counted as blocking; non-blocking findings outside the ledger pass (#930)" {
    _rprev 1
    # One new blocking finding is ledgered; the new Important and Minor findings
    # of _rev's body are not, and the report passes.
    _rre '1 blocking, 1 important, 1 minor' '- P1: resolved' '- N1: new - a second unquoted path'
    _rrecheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=1" ]
    _rre '0 blocking, 1 important' '- P1: resolved' '- N1: new - an Important finding ledgered'
    _rrecheck; _rej
}

@test "recheck review: a previous report without its count line is rejected (#930)" {
    _rev subagent 'Verdict: FIX-BEFORE-SHIP' > "$D/prev.md"
    _rre '0 blocking' '- P1: resolved'
    _rrecheck; _rej
    [[ "$stderr" == *prev* ]]
}

@test "class preship keeps the four signals (#930)" {
    local s
    for s in 'Verdict: PASS' '## Blocking' 'FAIL' '0 blocking, 0 major, 0 minor, 0 info'; do
        { echo 'context: subagent'; echo 'model: opus'; _body; echo "$s"; } > "$D/a.md"
        run --separate-stderr LINT "$D/a.md" subagent --class preship
        [ "$status" -eq 0 ] || { echo "preship [$s]: rc=$status err=$stderr" >&2; false; }
    done
    { echo 'context: subagent'; echo 'model: opus'; _body; } > "$D/a.md"
    run --separate-stderr LINT "$D/a.md" subagent --class preship
    [ "$status" -eq 1 ]
}

@test "recheck review: a count line written after the ledger, in its section, is the count line (#930)" {
    _rprev 2
    _rev subagent '## Previous findings' '- P1: resolved' '- P2: open - still unquoted' '' '1 blocking, 0 important' > "$D/r.md"
    _rrecheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=1" ]
}

# ---- #930: --class redmr (the Summary count line and the tagged headings) and
# --kind recheck (the ledger owes BLOCKING, MAJOR and UNCLASSIFIED). On PASS it
# prints blocking=<B> major=<M> unclassified=<U>.

# _red <ctx> <Summary line> <finding heading>...: a redmr report.
_red() {
    local ctx="$1" count="$2" h; shift 2
    printf 'context: %s\nmodel: fable (per-issue)\n\n# Red-team review — 2026-12-15\n\n## Summary\n%s\n\n## Findings\n' "$ctx" "$count"
    for h in "$@"; do printf '%s\nevidence: scripts/x.sh:1, the quoted line\n\n' "$h"; done
    printf '## Chain analysis\nNo two findings combine.\n'
}
_mcheck() { run --separate-stderr LINT "$D/r.md" subagent --class redmr --kind full; }

@test "class redmr: the Summary count line is required and must equal the tagged headings (#930)" {
    local ctx
    for ctx in subagent inline; do
        _red "$ctx" '1 blocking, 1 major, 0 minor, 0 info' '### [BLOCKING] a guard runs late' '### [MAJOR] a message misleads' > "$D/r.md"
        run --separate-stderr LINT "$D/r.md" "$ctx" --class redmr --kind full
        [ "$status" -eq 0 ] || { echo "$ctx: rc=$status err=$stderr" >&2; false; }
        [ "$output" = "blocking=1 major=1 unclassified=0" ]
    done
    _red subagent 'Nothing blocks.' > "$D/r.md"
    _mcheck; _rej                                                       # no count line
    { _red subagent 'Nothing blocks.'; echo '0 blocking, 0 major, 0 minor, 0 info'; } > "$D/r.md"
    _mcheck; _rej                                                       # outside Summary
    _red subagent 'Summary: 0 blocking, 0 major, 1 minor, 2 info.' > "$D/r.md"
    _mcheck; _rej                                                       # prose, not the line
    _red subagent '2 blocking, 0 major, 0 minor, 0 info' '### [BLOCKING] one' > "$D/r.md"
    _mcheck; _rej; [[ "$stderr" == *BLOCKING* ]]                        # B one above
    _red subagent '0 blocking, 0 major, 0 minor, 0 info' '### [BLOCKING] one' > "$D/r.md"
    _mcheck; _rej                                                       # B one below
    _red subagent '0 blocking, 2 major, 0 minor, 0 info' '### [MAJOR] one' > "$D/r.md"
    _mcheck; _rej; [[ "$stderr" == *MAJOR* ]]                           # M one above
    _red subagent '0 blocking, 0 major, 0 minor, 0 info' '### [MAJOR] one' > "$D/r.md"
    _mcheck; _rej                                                       # M one below
}

@test "class redmr: [UNCLASSIFIED] is counted apart; any other ### heading under Findings is rejected and named; --kind is mandatory (#930)" {
    _red subagent '1 blocking, 0 major, 0 minor, 0 info' '### [BLOCKING] a' '### [UNCLASSIFIED] cannot tell' > "$D/r.md"
    _mcheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=1 major=0 unclassified=1" ]
    _red subagent '0 blocking, 0 major, 0 minor, 0 info' '### A finding with no tag' > "$D/r.md"
    _mcheck; _rej
    [[ "$stderr" == *"### A finding with no tag"* ]]
    _red subagent '1 blocking, 0 major, 0 minor, 0 info' '### [blocking] lower case' > "$D/r.md"
    _mcheck; _rej
    local leg
    for leg in "--class redmr" "--class redmr --kind recheck" "--class redmr --kind full --prev $D/r.md" "--class redmr --prev $D/r.md"; do
        # shellcheck disable=SC2086  # the leg's words
        run --separate-stderr LINT "$D/r.md" subagent $leg
        [ "$status" -eq 2 ] || { echo "[$leg]: rc=$status err=$stderr" >&2; false; }
        [ -z "$output" ]
    done
}

@test "class redmr: Gut check and Chain analysis headings are not findings (#930)" {
    _red subagent '0 blocking, 1 major, 0 minor, 0 info' '### Gut check' '### [MAJOR] one' '### Chain analysis' > "$D/r.md"
    _mcheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=0 major=1 unclassified=0" ]
}

# _mprev: a previous redmr report: P1 BLOCKING, P2 MAJOR, P3 UNCLASSIFIED (the
# P order: BLOCKING, then MAJOR, then UNCLASSIFIED, each in report order).
_mprev() { _red subagent '1 blocking, 1 major, 0 minor, 0 info' '### [MAJOR] p2' '### [UNCLASSIFIED] p3' '### [BLOCKING] p1' > "$D/prev.md"; }
# _mre <count line> <headings, comma-free, | separated> <ledger line>...
_mre() {
    local count="$1" heads="$2" h; shift 2
    { printf 'context: subagent\nmodel: fable\n\n# Red-team re-check\n\n## Summary\n%s\n\n## Previous findings\n' "$count"
      printf '%s\n' "$@"
      printf '\n## Findings\n'
      IFS='|' read -ra hs <<< "$heads"
      for h in "${hs[@]}"; do [ -z "$h" ] || printf '%s\nevidence: the quoted line\n\n' "$h"; done
      printf '## Chain analysis\nNone.\n'; } > "$D/r.md"
}
_mrecheck() { run --separate-stderr LINT "$D/r.md" subagent --class redmr --kind recheck --prev "$D/prev.md"; }

@test "recheck redmr: MAJOR and UNCLASSIFIED are owed too; a lowered severity, a gap in N, or counts that differ from open plus new are rejected (#930)" {
    _mprev
    _mre '1 blocking, 1 major, 1 minor, 0 info' '### [BLOCKING] n1|### [MAJOR] p2|### [MINOR] p3' \
        '- P1: resolved by 1a2b3c4' '- P2: open major - still misleads' '- P3: open minor - classed by answer 04' '- N1: new blocking - the fix quotes nothing'
    _mrecheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=1 major=1 unclassified=0" ]
    _mre '0 blocking, 0 major, 0 minor, 0 info' '### [UNCLASSIFIED] n1' '- P1: resolved' '- P2: resolved' '- P3: resolved by answer 04' '- N1: new unclassified'
    _mrecheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=0 major=0 unclassified=1" ]
    _mre '0 blocking, 0 major, 0 minor, 0 info' '' '- P1: resolved' '- P3: resolved'
    _mrecheck; _rej                                                     # P2, a MAJOR, left out
    _mre '0 blocking, 0 major, 0 minor, 0 info' '' '- P1: resolved' '- P2: resolved'
    _mrecheck; _rej                                                     # P3, the UNCLASSIFIED, left out
    _mre '0 blocking, 1 major, 0 minor, 0 info' '### [MAJOR] p1' '- P1: open major' '- P2: resolved' '- P3: resolved'
    _mrecheck; _rej; [[ "$stderr" == *P1* ]]                            # a BLOCKING lowered to major
    _mre '0 blocking, 0 major, 1 minor, 0 info' '### [MINOR] p2' '- P1: resolved' '- P2: open minor' '- P3: resolved'
    _mrecheck; _rej                                                     # a MAJOR lowered to minor
    _mre '0 blocking, 0 major, 0 minor, 0 info' '' '- P1: open' '- P2: resolved' '- P3: resolved'
    _mrecheck; _rej                                                     # an open finding with no severity
    _mre '2 blocking, 0 major, 0 minor, 0 info' '### [BLOCKING] a|### [BLOCKING] b' '- P1: resolved' '- P2: resolved' '- P3: resolved' '- N1: new blocking' '- N3: new blocking'
    _mrecheck; _rej                                                     # a gap in the N ids
    _mre '1 blocking, 0 major, 0 minor, 0 info' '### [BLOCKING] a' '- P1: resolved' '- P2: open major' '- P3: resolved' '- N1: new blocking'
    _mrecheck; _rej                                                     # M is 0, the ledger has 1 open major
    _mre '0 blocking, 0 major, 0 minor, 0 info' '### [UNCLASSIFIED] a' '- P1: resolved' '- P2: resolved' '- P3: resolved'
    _mrecheck; _rej                                                     # U is 1, the ledger has no new unclassified
    _red subagent '0 blocking, 0 major, 0 minor, 0 info' > "$D/r.md"
    _mrecheck; _rej                                                     # no ledger
}

@test "recheck redmr: an empty ledger passes when nothing is owed or new (#930)" {
    _red subagent '0 blocking, 0 major, 1 minor, 0 info' '### [MINOR] a nit' > "$D/prev.md"
    _mre '0 blocking, 0 major, 0 minor, 0 info' ''
    _mrecheck
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
    [ "$output" = "blocking=0 major=0 unclassified=0" ]
}

@test "class redmr: a tagged finding heading outside ## Findings is rejected, not counted as nothing (#930)" {
  { _red subagent '0 blocking, 0 major, 0 minor, 0 info'; printf '\n## Notes\n### [BLOCKING] hidden outside Findings\nx\n'; } > "$D/r.md"
  _mcheck; _rej
  [[ "$stderr" == *"hidden outside Findings"* ]]
  { _red subagent '0 blocking, 0 major, 0 minor, 0 info' | sed 's/^## Summary$/### [UNCLASSIFIED] above the summary\n\n## Summary/'; } > "$D/r.md"
  _mcheck; _rej
}
