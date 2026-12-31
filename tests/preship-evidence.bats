#!/usr/bin/env bats
# bats file_tags=gitbash
# #359 preship-evidence.sh — verification #4. Reads mr.md + suite-count artifact +
# git; no bats/pytest execution, so no nesting concern.
load 'helpers/common'
bats_require_minimum_version 1.5.0   # #1122: run --separate-stderr

# Baseline = the seed commit; add one more commit so baseline..HEAD has changes.
setup() {
    devagent_test_setup
    cd "$SOURCE_DIR" || return
    echo one > f1.txt && git add -A && git commit -q -m one
    BASELINE="$(git rev-parse HEAD)"
    echo two > f2.txt && git add -A && git commit -q -m two   # 1 file changed vs baseline
    HEAD_SHA="$(git rev-parse HEAD)"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$BASELINE"
    # #660: preship-evidence checks the artifact's branch: against the issue's recorded
    # branch; SOURCE_DIR (devagent_test_setup) is on main.
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch main
    mkdir -p "$DEVDOC_DIR/Issue-1/analysis"
}
teardown() { devagent_test_teardown; }

# #660: every artifact carries branch:/upstream: (preship-evidence fails one without
# them). These writers stay tree-less ON PURPOSE: the tree=unstamped back-compat
# shape, whose verdict tests/suite-tree-guard.bats pins.
# $1=head $2=dirty $3=bats-ok $4=plan $5=notok $6=passed $7=failed
_artifact() {
    printf 'head: %s  dirty: %s\nbats: %s/%s notok=%s\npytest: %s passed, %s failed\nbranch: main\nupstream: (no-origin)\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" "$7" \
        > "$DEVDOC_DIR/Issue-1/analysis/2026-07-09-suite-count.txt"
}
# $1=suite-line $2=files-n  (writes an mr.md with an Evidence block)
_mr() {
    { echo '## Summary'; echo 'x'; echo '## Evidence'
      echo "suite: $1"; echo "files: $2 changed"; } > "$DEVDOC_DIR/Issue-1/mr.md"
}
_run() { run "$DEVAGENT_ROOT/scripts/preship-evidence.sh" "$TEST_PROJECT" Issue-1; }

# #677: step-13 analyzer lines in the Evidence block. _D is the newest date, _D1 the day
# before it. Fixture shapes mirror the real writers (analyze-shellcheck.sh,
# static_analysis_diff.py via analyze-static.sh, analyze-sanitizers.sh).
_D=2026-10-04
_D1=2026-10-03
_base677() {
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 1
}
# _s13 <basename> <line>... - write a step-13 artifact, one argument per line.
_s13() { local b="$1"; shift; printf '%s\n' "$@" > "$DEVDOC_DIR/Issue-1/analysis/$b"; }
# _ev <line> - append a line to mr.md; _mr ends inside ## Evidence, so it lands there.
_ev() { printf '%s\n' "$1" >> "$DEVDOC_DIR/Issue-1/mr.md"; }
# _s13_sc <basename> <analyzer line> - a shellcheck-family artifact header.
_s13_sc() {
    _s13 "$1" '=== shellcheck (diff-scoped + untracked) ===' "date: $_D" 'baseline: 0000000' \
        "$2" 'scope: 0 file(s)' 'NEW findings: 0 (empty scope)'
}
# _s13_static <basename> <analyzer line> - the progress stream above the summary.
_s13_static() { _s13 "$1" 'Running cppcheck...' "$2" '' '## Static Analysis Summary'; }
# _s13_san <basename> <tag> [<extra line>...] - line 1 the tag, line 2 the stamp.
_s13_san() {
    local b="$1" t="$2"; shift 2
    _s13 "$b" "=== $t ===" "analyzer: $t GNU 99.1.0 (C)" \
        '-- The C compiler identification is GNU 99.1.0' '-- Configuring done' "$@"
}
# _cr_count <file> - how many CR bytes it holds, counted from od's text, never by a
# grep or sed over the CR-bearing file itself (Git Bash hides the CR from those).
_cr_count() {
    od -An -c "$1" | awk '{ for (i = 1; i <= NF; i++) if ($i == "\\r") n++ } END { print n + 0 }'
}
# _fails - how many '  - ' failure entries the run reported.
_fails() { grep -c '^  - ' <<<"$output" || true; }

@test "preship-evidence: matching Evidence → rc 0 (#359)" {
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence: suite count off by one → nonzero naming both (#359)" {
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    _mr "101/100 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"101/100"* ]] && [[ "$output" == *"100/100"* ]]
}

@test "preship-evidence: stale head → nonzero (#359)" {
    _artifact "deadbeefdeadbeef" no 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ deadbeefdeadbeef" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"head"* ]]
}

@test "preship-evidence: dirty tree → nonzero (#359)" {
    _artifact "$HEAD_SHA" yes 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"dirty"* ]]
}

@test "preship-evidence: TRUNCATED run (ok<plan, notok=0) → nonzero naming truncation (#406)" {
    # A killed bats run: 500 of 992 ran, 0 failures — looks green, isn't.
    _artifact "$HEAD_SHA" no 500 992 0 20 0
    _mr "500/992 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"truncated"* ]]
    [[ "$output" == *"500 of 992"* ]]
}

@test "preship-evidence: legit-failing run (notok>0) is NOT mislabeled truncated (#406)" {
    # ok<plan because a test FAILED, not because the run was cut short — the notok
    # check reports it; the truncation assert (gated on notok==0) must stay silent.
    _artifact "$HEAD_SHA" no 99 100 1 20 0
    _mr "99/100 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"notok"* ]]
    [[ "$output" != *"truncated"* ]]
}

@test "preship-evidence: notok>0 → nonzero (#359)" {
    _artifact "$HEAD_SHA" no 99 100 1 20 0
    _mr "99/100 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"notok"* ]]
}

@test "preship-evidence: files count mismatch → nonzero (#359)" {
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 7   # actual is 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"files"* ]]
}

@test "preship-evidence: unset baseline_sha → die (#359)" {
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha ""
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"baseline"* ]]
}

@test "preship-evidence: mr.md with no Evidence block → warn + rc 0 (#359 back-compat)" {
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    { echo '## Summary'; echo 'no evidence block here'; } > "$DEVDOC_DIR/Issue-1/mr.md"
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARN"* ]]
}

# $1=head  → writes a no-framework (neither bats nor pytest) suite-count artifact.
# Delegates to _artifact_raw (defined below) so the artifact's printf template has ONE
# home in this file: #571 added a tree: line to the format and had to touch every
# writer, and a missed one leaves a test passing against a format nothing emits.
_artifact_none() { _artifact_raw "(none)" "(none)" "$1"; }

@test "preship-evidence: no-framework project reconciles 'suite: none' → rc 0 (#411)" {
    _artifact_none "$HEAD_SHA"
    _mr "none @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence: no-framework artifact vs a bats-style Evidence line → nonzero, names 'none @' (#411)" {
    _artifact_none "$HEAD_SHA"
    _mr "0/0 bats, 0 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"none @"* ]]
}

@test "preship-evidence: end-to-end no-framework (run-suite → preship) clean (#411)" {
    # SOURCE_DIR has no tests/*.bats or tests/test_*.py → run-suite writes (none)/(none).
    run "$DEVAGENT_ROOT/scripts/run-suite.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -q '^bats: (none)$'   "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    grep -q '^pytest: (none)$' "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    _mr "none @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
}

# #466: write the two framework lines VERBATIM, so single-framework and error
# artifacts are expressible. $1=bats-line-body $2=pytest-line-body $3=head (opt)
_artifact_raw() {
    printf 'head: %s  dirty: no\nbats: %s\npytest: %s\nbranch: main\nupstream: (no-origin)\n' "${3:-$HEAD_SHA}" "$1" "$2" \
        > "$DEVDOC_DIR/Issue-1/analysis/2026-07-09-suite-count.txt"
}

@test "preship-evidence: bats-only artifact reconciles '<n>/<m> bats @ sha' (#466)" {
    _artifact_raw "285/285 notok=0" "(none)"
    _mr "285/285 bats @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence: bats-only REJECTS the legacy ', 0 pytest' false green (#572 MINOR-5)" {
    # "0 pytest" reads as a measured zero; the framework is ABSENT. Different facts.
    _artifact_raw "285/285 notok=0" "(none)"
    _mr "285/285 bats, 0 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"285/285 bats @ $HEAD_SHA"* ]]   # names the correct line
}

@test "preship-evidence: pytest-only artifact reconciles '<k> pytest @ sha' (#466)" {
    _artifact_raw "(none)" "51 passed, 0 failed"
    _mr "51 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence: pytest: (error) FAILS and does not suppress a second failure (#466)" {
    # The (error) verdict is a fails+= entry, NOT a die: this script's contract is to
    # accumulate and report every failure at once. A die would hand the operator one
    # failure per round-trip. Pair it with a stale head so the report must name BOTH.
    _artifact_raw "285/285 notok=0" "(error)" "deadbeefdeadbeef"
    _mr "285/285 bats @ deadbeefdeadbeef" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"(error)"* ]]
    [[ "$output" == *"head"* ]]
}

@test "preship-evidence: unparseable bats: line FAILS without emitting '/ bats' (#466)" {
    _artifact_raw "garbage" "(none)"
    _mr "anything @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" != *"/ bats"* ]]
}

@test "#466 sweep: every documentation home of the suite: format carries the single-framework forms" {
    # The bats-only and pytest-only forms are what #466 introduces. Assert each home
    # separately and by an ANCHORED pattern: a bare 'pytest @ <sha>' grep is satisfied
    # by the pre-existing BOTH-frameworks form, so that leg could never redden
    # (register Issue-151/Issue-337 — a vacuous presence guard).
    # #894: every home spells the SHA <full head sha>, because the checker compares the
    # artifact's full head: byte for byte and a short <sha>/<head-sha> read as the
    # git log --oneline form (three preship failures). The spec is a home too (Task 1's
    # census), and the absence leg below retires the old spellings everywhere they stood.
    local f
    local homes=("$DEVAGENT_ROOT/templates/mr_template.md"
                 "$DEVAGENT_ROOT/skills/core-draft-mr/SKILL.md"
                 "$DEVAGENT_ROOT/agents/preship-verifier.md"
                 "$DEVAGENT_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md")
    [ "${#homes[@]}" -eq 4 ]
    for f in "${homes[@]}"; do
        [ "$(grep -cF 'bats @ <full head sha>' "$f")" -ge 1 ] \
            || { echo "no bats-only form in $f"; return 1; }
        # The pytest-only form is a 'pytest @ <sha>' that is NOT the tail of the
        # both-frameworks form, whose distinguishing token is the 'bats,' separator.
        # Deliberately no bracket expression: '[^a-z]' is collation-dependent, so an
        # anchored character-class version returned a different count under LC_ALL than
        # under the ambient locale (register Issue-106 — running a VARIANT of a command
        # is not running it). This pins the CLAIM, not one phrasing of it.
        [ "$(grep -F 'pytest @ <full head sha>' "$f" | grep -vc 'bats,')" -ge 1 ] \
            || { echo "no pytest-only form in $f"; return 1; }
    done
    # Absence: no home, and neither script that rebuilds the line, still says <sha> or
    # <head-sha>. Planted control first, so a grep that matches nothing cannot pass.
    [ "$(printf 'x @ <sha>\ny @ <head-sha>\n' | grep -cE '@ <(head-)?sha>')" -eq 2 ]
    for f in "${homes[@]}" "$DEVAGENT_ROOT/scripts/preship-evidence.sh" "$DEVAGENT_ROOT/scripts/lib/evidence.sh"; do
        run grep -cE '@ <(head-)?sha>' "$f"
        [ "$status" -eq 1 ] && [ "$output" = 0 ] || { echo "$f still says <sha>/<head-sha>"; return 1; }
    done
}

@test "preship-evidence: (error) refuses even with NO Evidence block — the gate is not bypassable (#466 review MAJOR-2)" {
    # Deleting the Evidence block used to skip the (error) refusal entirely, because
    # the #149 back-compat exit runs before the artifact is ever read — while four
    # homes claimed the gate could not be bypassed. An unenforced measurement is not a
    # control (register lawFirm Issue-14).
    _artifact_raw "285/285 notok=0" "(error)"
    { echo '## Summary'; echo 'x'; } > "$DEVDOC_DIR/Issue-1/mr.md"   # no ## Evidence
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"(error)"* ]]
}

@test "preship-evidence: a no-Evidence mr.md with a MEASURED artifact still passes (#149 back-compat)" {
    # The MAJOR-2 fix must not swallow the #149 rule it sits above: a legacy issue with
    # no Evidence block stays shippable when the suite was actually measured.
    _artifact_raw "285/285 notok=0" "20 passed, 0 failed"
    { echo '## Summary'; echo 'x'; } > "$DEVDOC_DIR/Issue-1/mr.md"
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence: a no-Evidence mr.md with NO artifact at all still passes (#149 back-compat)" {
    # The early check must not turn "no artifact" into a failure — that is the #149
    # path proper, and the early glob is guarded on non-empty for exactly this reason.
    rm -f "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    { echo '## Summary'; echo 'x'; } > "$DEVDOC_DIR/Issue-1/mr.md"
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence: an unparseable bats: line is REPORTED, not silently dropped (#466 review MINOR-1)" {
    # The prior test asserted only rc!=0 and the absence of "/ bats" — both satisfied
    # by the suite-line mismatch alone, so deleting the fails+= verdict left the suite
    # green (mutation-proven in review). Pin the verdict itself: with a real pytest
    # count beside it, dropping the verdict reconstructs a copyable "51 pytest @ <sha>"
    # and a bats suite whose counts could not be read vanishes from the Evidence.
    _artifact_raw "garbage" "51 passed, 0 failed"
    _mr "51 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to reconstruct"* ]]
    [[ "$output" == *"bats:"* ]]
}

@test "preship-evidence: an unparseable pytest: line is REPORTED, not silently dropped (#466 review MINOR-1)" {
    # Mirror of the above — this leg had no test at all.
    _artifact_raw "285/285 notok=0" "garbage"
    _mr "285/285 bats @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to reconstruct"* ]]
    [[ "$output" == *"pytest:"* ]]
}

@test "preship-evidence: a pre-#466 TWO-FIELD pytest line still parses (back-compat)" {
    # Artifacts written before the errors field exist on disk. The errors sed simply
    # finds nothing and defaults to 0 — an absent field must not read as a failure.
    _artifact_raw "285/285 notok=0" "20 passed, 0 failed"
    _mr "285/285 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence: a non-zero pytest ERROR count fails the suite-green check (#466 redmr)" {
    # An error is not a "failed", so this was invisible: `2 passed, 1 error` reconciled
    # green. bats has had the equivalent invariant since #406.
    _artifact_raw "285/285 notok=0" "2 passed, 0 failed, 1 errors"
    _mr "285/285 bats, 2 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -ne 0 ]
    [[ "$output" == *"errors=1"* ]]
}

@test "preship-evidence: a zero pytest ERROR count is still green (#466 redmr)" {
    _artifact_raw "285/285 notok=0" "2 passed, 0 failed, 0 errors"
    _mr "285/285 bats, 2 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
}

# #601: whitespace in a framework line must not decide the gate. Leading padding reads
# as the single-space form, a trailing blank after '(none)' fails loudly as unparseable,
# and a padded '(error)' is refused even with no Evidence block. The fixture greps are
# vacuity guards against a helper that trims its arguments. Declared blind spots:
# _artifact_raw always writes '<key>: ', so a parse needing exactly one literal space
# stays green; a trailing-blank '(error)' with no Evidence block is unparseable, which
# the #149 exit lets through with its WARN. Of the message tokens, only C/D's
# 'refusing to reconstruct' is mutation-proven; the others are belt-and-braces.

@test "preship-evidence: column-padded bats (none) and tab-padded pytest count reconcile pytest-only (#601)" {
    _artifact_raw "  (none)" $'\t158 passed, 0 failed, 0 errors'
    grep -q '^bats:   (none)$' "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    grep -q $'^pytest: \t158 passed' "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    _mr "158 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"(158 pytest @ $HEAD_SHA; files=1)"* ]]
}

@test "preship-evidence: tab-padded bats count and column-padded pytest (none) reconcile bats-only (#601)" {
    _artifact_raw $'\t285/285 notok=0' "  (none)"
    grep -q $'^bats: \t285/285 notok=0$' "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    grep -q '^pytest:   (none)$' "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    _mr "285/285 bats @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"(285/285 bats @ $HEAD_SHA; files=1)"* ]]
}

@test "preship-evidence: trailing blank after bats (none) FAILS as unparseable, not silently absent (#601)" {
    # Paired with a real pytest count so the suite line itself MATCHES (bats adds no
    # part either way): the named verdict is then the only failure, and rc 1 is its alone.
    _artifact_raw "(none) " "158 passed, 0 failed, 0 errors"
    grep -q '^bats: (none) $' "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    _mr "158 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"'bats:' line"* ]]
    [[ "$output" == *"refusing to reconstruct"* ]]
    [[ "$output" != *"suite line mismatch"* ]]
}

@test "preship-evidence: trailing blank after pytest (none) FAILS as unparseable, not silently absent (#601)" {
    _artifact_raw "285/285 notok=0" "(none) "
    grep -q '^pytest: (none) $' "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    _mr "285/285 bats @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"'pytest:' line"* ]]
    [[ "$output" == *"refusing to reconstruct"* ]]
    [[ "$output" != *"suite line mismatch"* ]]
}

@test "preship-evidence: padded pytest (error) with NO Evidence block is still refused (#601)" {
    # Before #601 the early refusal above the #149 exit matched '^pytest: (error)$'
    # exactly, so this artifact exited 0 with the WARN while the main path refused it.
    _artifact_raw "285/285 notok=0" "  (error)"
    grep -q '^pytest:   (error)$' "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt
    { echo '## Summary'; echo 'x'; } > "$DEVDOC_DIR/Issue-1/mr.md"   # no ## Evidence
    _run
    # The not-the-WARN leg comes FIRST, so a red E names the #149 WARN path directly.
    [[ "$output" != *"skipping evidence checks"* ]]
    [ "$status" -eq 1 ]
    [[ "$output" == *"(error)"* ]]
}

# #677: step 14 copies every counted analyzer: line of the newest step-13 artifacts into
# the Evidence block, whole; preship FAILS an unbacked or repeated one and WARNS (rc
# unchanged) about each one the block omits. One @test per leg, so each can redden alone.

@test "preship-evidence #677 (i): a copied shellcheck stamp passes with no omission warning" {
    _base677
    _s13_sc "$_D-shellcheck.txt" 'analyzer: shellcheck 0.8.0'
    _ev 'analyzer: shellcheck 0.8.0'
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"analyzer line omitted"* ]]
}

@test "preship-evidence #677 (ii): a retyped version fails as not backed, naming the counted line" {
    _base677
    _s13_sc "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0'
    _ev 'analyzer: shellcheck 0.11'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"Evidence analyzer line not backed"* ]]
    [[ "$output" == *"'analyzer: shellcheck 0.11.0'"* ]]
    [ "$(_fails)" -eq 1 ]
}

@test "preship-evidence #677 (iii): a copied (version unknown) stamp passes" {
    _base677
    _s13_sc "$_D-shellcheck.txt" 'analyzer: shellcheck (version unknown)'
    _ev 'analyzer: shellcheck (version unknown)'
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence #677 (iv): a pre-#657 shellcheck artifact (no stamp) changes nothing" {
    _base677
    _run
    [ "$status" -eq 0 ]
    local before="$output"
    _s13 "$_D-shellcheck.txt" '=== shellcheck (diff-scoped + untracked) ===' "date: $_D" \
        'baseline: 0000000' 'scope: 0 file(s)' 'NEW findings: 0 (empty scope)'
    _run
    [ "$status" -eq 0 ]
    [ "$output" = "$before" ]
}

@test "preship-evidence #677 (v): an Evidence stamp with no step-13 artifact fails, none to copy" {
    _base677
    _ev 'analyzer: shellcheck 0.11.0'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"there are none to copy"* ]]
    [ "$(_fails)" -eq 1 ]
}

@test "preship-evidence #677 (vi-a): a probe file sorting after the real artifact is never selected" {
    _base677
    _s13_sc "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0'
    _s13 "$_D-t1-shellcheck.txt" 'analyzer: shellcheck 9.9.9-stub'
    _ev 'analyzer: shellcheck 9.9.9-stub'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"Evidence analyzer line not backed"* ]]
    [ "$(_fails)" -eq 1 ]
}

@test "preship-evidence #677 (vi-b): beside a probe file, the real artifact's stamp passes" {
    _base677
    _s13_sc "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0'
    _s13 "$_D-t1-shellcheck.txt" 'analyzer: shellcheck 9.9.9-stub'
    _ev 'analyzer: shellcheck 0.11.0'
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"analyzer line omitted"* ]]
}

@test "preship-evidence #677 (vii): a copied static stamp passes" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence #677 (viii-a): a CRLF artifact stamp matches an LF Evidence line" {
    _base677
    printf 'Running cppcheck...\nanalyzer: cppcheck 9.9.9-stub\r\n\n## Static Analysis Summary\n' \
        > "$DEVDOC_DIR/Issue-1/analysis/$_D-static.txt"
    [ "$(_cr_count "$DEVDOC_DIR/Issue-1/analysis/$_D-static.txt")" -eq 1 ]
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence #677 (viii-b): a CRLF Evidence line matches an LF artifact stamp" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    printf '%s\r\n' 'analyzer: cppcheck 9.9.9-stub' >> "$DEVDOC_DIR/Issue-1/mr.md"
    [ "$(_cr_count "$DEVDOC_DIR/Issue-1/mr.md")" -eq 1 ]
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence #677 (ix): an omitted stamp warns before an unchanged PASS line, rc 0" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _run
    [ "$status" -eq 0 ]
    local pass="${lines[-1]}" last i w=-1
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"Evidence analyzer line omitted"* ]]
    [[ "$output" == *"analyzer: cppcheck 9.9.9-stub"* ]]
    last=$(( ${#lines[@]} - 1 ))
    [ "${lines[$last]}" = "$pass" ]
    for i in "${!lines[@]}"; do
        if [[ "${lines[$i]}" == *"Evidence analyzer line omitted"* ]]; then w="$i"; fi
    done
    [ "$w" -ge 0 ]
    [ "$w" -lt "$last" ]
}

@test "preship-evidence #677 (x): an exact repeat fails as repeated" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"Evidence analyzer line repeated"* ]]
    [[ "$output" == *"2 times"* ]]
    [ "$(_fails)" -eq 1 ]
}

@test "preship-evidence #677 (xi-a): static and sanitizer stamps both copied pass" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _s13_san "$_D-asan.txt" asan 'analyzer: stray'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: asan GNU 99.1.0 (C)'
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence #677 (xi-b): a sanitizer column-0 line past line 2 is not counted" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _s13_san "$_D-asan.txt" asan 'analyzer: stray'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: asan GNU 99.1.0 (C)'
    _ev 'analyzer: stray'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"Evidence analyzer line not backed"* ]]
    [[ "$output" == *"'analyzer: cppcheck 9.9.9-stub', 'analyzer: asan GNU 99.1.0 (C)'"* ]]
    [ "$(_fails)" -eq 1 ]
}

@test "preship-evidence #677 (xi-c): the omitted static stamp is warned about beside a copied asan one" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _s13_san "$_D-asan.txt" asan 'analyzer: stray'
    _ev 'analyzer: asan GNU 99.1.0 (C)'
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"Evidence analyzer line omitted"*"analyzer: cppcheck 9.9.9-stub"* ]]
}

@test "preship-evidence #677 (xii-a): the newest is chosen per name, not across names" {
    _base677
    _s13_san "$_D1-asan.txt" asan
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: asan GNU 99.1.0 (C)'
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence #677 (xii-b): an older artifact's stamp is not backed" {
    _base677
    _s13_san "$_D1-asan.txt" asan
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _s13_static "$_D1-static.txt" 'analyzer: cppcheck 1.0.0-old'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: asan GNU 99.1.0 (C)'
    _ev 'analyzer: cppcheck 1.0.0-old'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"Evidence analyzer line not backed: mr.md has 'analyzer: cppcheck 1.0.0-old'"* ]]
    [ "$(_fails)" -eq 1 ]
}

@test "preship-evidence #677 (xiii-a): the real analyze-shellcheck.sh stamp, copied, passes" {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not on PATH: no real producer"
    _base677
    DEVAGENT_DATE_OVERRIDE=2026-07-10 run "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    local line
    line="$(grep -x 'analyzer: shellcheck .*' "$DEVDOC_DIR/Issue-1/analysis/2026-07-10-shellcheck.txt")"
    [ -n "$line" ]
    _ev "$line"
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"analyzer line omitted"* ]]
}

@test "preship-evidence #677 (xiii-b): the real analyze-shellcheck.sh stamp, omitted, is warned about" {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not on PATH: no real producer"
    _base677
    DEVAGENT_DATE_OVERRIDE=2026-07-10 run "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    local line
    line="$(grep -x 'analyzer: shellcheck .*' "$DEVDOC_DIR/Issue-1/analysis/2026-07-10-shellcheck.txt")"
    [ -n "$line" ]
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"Evidence analyzer line omitted"*"(or files:): $line"* ]]
}

@test "preship-evidence #677 (xiv): one stamp counted in two artifacts is warned about once" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: tsan GNU 99.1.0 (C)'
    _s13_san "$_D-tsan.txt" tsan
    _run
    [ "$status" -eq 0 ]
    [ "$(grep -c 'Evidence analyzer line omitted' <<<"$output")" -eq 1 ]
}

@test "#857 a <date>-suite.tap beside the artifact leaves preship-evidence's output unchanged" {
    # run-suite keeps a red run's raw bats stream beside the artifact (#857). No reader
    # may take it for an artifact: not by its date, and not as the newest file.
    _base677
    _run
    local saved_status="$status" saved="$output" f
    # One on the artifact's own date, one dated after every other name. Each holds TAP
    # rows and two lines shaped like the artifact's own.
    for f in 2026-07-09-suite.tap 2099-12-31-suite.tap; do
        printf '%s\n' '1..3' 'ok 1 a' 'not ok 2 b' 'head: 0000000  dirty: yes' 'bats: 1/3 notok=1' \
            > "$DEVDOC_DIR/Issue-1/analysis/$f"
    done
    _run
    [ "$status" -eq "$saved_status" ]
    [ "$output" = "$saved" ]
    [[ "$saved" == *"PASS"* ]]      # the comparison happened on the pass path
}

@test "preship-evidence #677 (xv): the template's indented comment text is never counted" {
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    _s13_sc "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0'
    { echo '## Summary'; echo 'x'; echo '## Evidence'
      awk '/^## Evidence/{f=1;next} /^## /{f=0} f' "$DEVAGENT_ROOT/templates/mr_template.md" \
          | grep -v -e '^suite:' -e '^files:' -e '^platform:'
      echo "suite: 100/100 bats, 20 pytest @ $HEAD_SHA"; echo 'files: 1 changed'
      echo 'analyzer: shellcheck 0.11.0'; echo '## Checklist'; } > "$DEVDOC_DIR/Issue-1/mr.md"
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"not backed"* ]]
}

@test "preship-evidence #677 (xvi): a line both repeated and unbacked yields two entries" {
    _base677
    _s13_sc "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0'
    _ev 'analyzer: shellcheck 0.11'
    _ev 'analyzer: shellcheck 0.11'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"Evidence analyzer line repeated"* ]]
    [[ "$output" == *"Evidence analyzer line not backed"* ]]
    [ "$(_fails)" -eq 2 ]
}

@test "preship-evidence #677 (xvii): an unreadable newest step-13 artifact dies, never an empty set" {
    if [ "$(id -u)" -eq 0 ]; then skip "root reads anything"; fi
    _base677
    local f="$DEVDOC_DIR/Issue-1/analysis/$_D-shellcheck.txt"
    _s13_sc "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0'
    chmod 000 "$f"
    if [ -r "$f" ]; then chmod 644 "$f"; skip "chmod is a no-op on this filesystem"; fi
    _run
    chmod 644 "$f"
    [ "$status" -eq 1 ]
    [[ "$output" == *"cannot read step-13 artifact $f (#677)"* ]]
    [[ "$output" != *"PASS"* ]]
}

@test "preship-evidence #677 (R1): pasting the line the omission warning names clears it" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"Paste it whole after platform: (or files:): "* ]]
    local line="${output#*Paste it whole after platform: (or files:): }"
    line="${line%%$'\n'*}"
    [ -n "$line" ]
    _ev "$line"
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"analyzer line omitted"* ]]
}

@test "preship-evidence #677 (R2): replacing the unbacked line with the named counted line clears it" {
    _base677
    _s13_sc "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0'
    _ev 'analyzer: shellcheck 0.11'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"The counted lines are: '"* ]]
    local line="${output#*The counted lines are: \'}"
    line="${line%%\'*}"
    [ -n "$line" ]
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 1
    _ev "$line"
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence #677 (R3): deleting a stamp with none to copy clears it" {
    _base677
    _ev 'analyzer: shellcheck 0.11.0'
    _run
    [ "$status" -eq 1 ]
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 1
    _run
    [ "$status" -eq 0 ]
}

@test "preship-evidence #677 (R4): keeping one of a repeated stamp clears it" {
    _base677
    _s13_static "$_D-static.txt" 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _run
    [ "$status" -eq 1 ]
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 1
    _ev 'analyzer: cppcheck 9.9.9-stub'
    _run
    [ "$status" -eq 0 ]
}

@test "#677 pin (P1): the skill and the template carry the checker's step-13 regex and copy rule" {
    local re skill step4 tmpl block
    re="$(sed -n "s/^_s13_re='\(.*\)'\$/\1/p" "$DEVAGENT_ROOT/scripts/preship-evidence.sh")"
    [ -n "$re" ]
    skill="$(tr -s '[:space:]' ' ' < "$DEVAGENT_ROOT/skills/core-draft-mr/SKILL.md")"
    [[ "$skill" == *"$re"* ]]
    [[ "$skill" == *"line 2"* ]]
    # shellcheck disable=SC2016  # literal markdown backticks in the pinned phrase
    [[ "$skill" == *'line 2 of an `asan`, `ubsan` or `tsan` one, if it starts `analyzer:`'* ]]
    [[ "$skill" == *"(version unknown)"* ]]
    [[ "$skill" == *"the suite run"* ]]
    step4="$(awk '/4[.] [*][*]Fill Testing section[.][*][*]/{f=1} /5[.] [*][*]Fill Checklist/{f=0} f' \
        "$DEVAGENT_ROOT/skills/core-draft-mr/SKILL.md" | tr -s '[:space:]' ' ')"
    [ -n "$step4" ]
    [[ "$step4" == *"counts only"* ]]
    [[ "$step4" == *"Evidence block"* ]]
    [[ "$step4" != *"<version>"* ]]
    tmpl="$(tr -s '[:space:]' ' ' < "$DEVAGENT_ROOT/templates/mr_template.md")"
    [[ "$tmpl" == *"$re"* ]]
    [[ "$tmpl" == *"line 2 of asan/ubsan/tsan if it starts analyzer:"* ]]
    block="$(awk '/^## Evidence/{f=1;next} /^## /{f=0} f' "$DEVAGENT_ROOT/templates/mr_template.md")"
    run grep -c '^analyzer:' <<<"$block"
    [ "$status" -eq 1 ]
    [ "$output" = 0 ]
    # Planted control: the same grep does count a column-0 line.
    run grep -c '^analyzer:' <<<'analyzer: x'
    [ "$output" = 1 ]
}

@test "#677 pin (P2): the verifier's step 4 and the checker header name the analyzer lines" {
    local p
    p="$(awk '/[*][*]Evidence cross-check[.][*][*]/{f=1} f && /[*][*]`TREE UNATTESTED`[*][*]/{exit} f' "$DEVAGENT_ROOT/agents/preship-verifier.md" | tr -s '[:space:]' ' ')"
    [ -n "$p" ]
    [[ "$p" == *"analyzer:"* ]]
    [[ "$p" == *"omitted"* ]]
    [[ "$p" == *"quote"* ]]
    grep -qF '#677 ANALYZER LINES (not a rung' "$DEVAGENT_ROOT/scripts/preship-evidence.sh"
}

# --- #894: the suite-line mismatch names the stamper ------------------------------
# _art894 - an artifact the stamper accepts: the canonical tree, a valid platform: line
# and the full head (bats 100/100, pytest 20).
_art894() {
    printf 'head: %s  dirty: no\ntree: %s\nbats: 100/100 notok=0\npytest: 20 passed, 0 failed\nbranch: main\nupstream: (no-origin)\nplatform: os=Linux kernel=6.6.87 fs=ext4 modes=posix\n' \
        "$HEAD_SHA" "$(cd "$SOURCE_DIR" && pwd -P)" > "$DEVDOC_DIR/Issue-1/analysis/2026-07-09-suite-count.txt"
}

@test "#894 remedy: a short-SHA suite line names evidence-stamp.sh, and running it as printed clears the mismatch" {
    local cmd
    _art894
    _mr "100/100 bats, 20 pytest @ ${HEAD_SHA:0:7}" 1          # the incident shape
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *'scripts/evidence-stamp.sh" testproj Issue-1'* ]]
    [[ "$output" == *'$CLAUDE_PLUGIN_ROOT'* ]]                # printed literally, as :363's is
    [[ "$output" == *"never by hand (#894)"* ]]
    # register 353: the printed remedy, executed as printed.
    cmd="$(printf '%s\n' "$output" | grep -o '`bash "$CLAUDE_PLUGIN_ROOT/scripts/evidence-stamp.sh"[^`]*`' | head -1)"
    cmd="${cmd//\`/}"
    [ -n "$cmd" ]
    CLAUDE_PLUGIN_ROOT="$DEVAGENT_ROOT" run bash -c "$cmd"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    _run
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "#894 remedy-crlf: a CRLF suite line points at #849, not at the stamper" {
    # The CR stays in the line this checker reads only on a GNU userland; Git Bash's
    # text-mode sed strips it, so there the line matches and nothing fails (#849).
    case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) skip "Git Bash strips the CR this leg needs (#849)" ;; esac
    _art894
    printf '## Summary\r\nx\r\n## Evidence\r\nsuite: 100/100 bats, 20 pytest @ %s\r\nfiles: 1 changed\r\n' \
        "$HEAD_SHA" > "$DEVDOC_DIR/Issue-1/mr.md"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"Evidence suite line mismatch"* ]]
    [[ "$output" == *"#849"* ]]
    [[ "$output" != *"evidence-stamp.sh"* ]]
}

@test "#894 D6: a git diff that fails while counting files: is reported, never counted as 0" {
    local bad=0123456789abcdef0123456789abcdef01234567           # no such commit
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ $HEAD_SHA" 1
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$bad"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"Evidence files: git diff $bad..HEAD failed — cannot count (#894)"* ]]
    [[ "$output" != *"files mismatch"* ]]
}

# ---- #1122: --attestable-exit ----------------------------------------------------
# The opt-in flag exits 4, not 1, when EVERY failure is an absent attestation (TREE
# UNATTESTED or UPSTREAM UNATTESTED raised because no --attest-tree / --attest-upstream
# was supplied). Every other failure, a refuted attestation included, stays 1, and stderr
# never changes. Without the flag nothing changes (the 64 tests above are unedited).
F1122=/nonexistent/other-env/devagent                    # a VALUE, never created
P1122='os=MINGW64_NT-10.0-26200 kernel=3.6.9-b4195d69.x86_64 fs=ntfs modes=no-op'   # undeclared below
# _art1122 <tree> <upstream> [dirty] [platform]: the ONE writer for this block. <tree> is
# `here` (SOURCE_DIR's canonical path, so the tree rung reads checked) or a literal; mr.md's
# Evidence matches a 1/1 bats artifact at HEAD, so each case fails only on its own rungs.
_art1122() {
    local t="$1"; [ "$t" = here ] && t="$(cd "$SOURCE_DIR" && pwd -P)"
    {   printf 'head: %s  dirty: %s\ntree: %s\n' "$HEAD_SHA" "${3:-no}" "$t"
        printf 'bats: 1/1 notok=0\npytest: (none)\nbranch: main\nupstream: %s\n' "$2"
        [ -z "${4:-}" ] || printf 'platform: %s\n' "$4"
    } > "$DEVDOC_DIR/Issue-1/analysis/2026-07-09-suite-count.txt"
    { echo '## Summary'; echo x; echo '## Evidence'
      echo "suite: 1/1 bats @ $HEAD_SHA"; echo "files: 1 changed"
      [ -z "${4:-}" ] || echo "platform: $4"; } > "$DEVDOC_DIR/Issue-1/mr.md"
}
# _declare1122: evidence_platforms = ["os=Linux fs=ext4"] in this test's project table.
_declare1122() {
    local cfg="$HOME/.claude/devagent/config.toml"
    awk -v hdr="[project.$TEST_PROJECT]" \
        '{ print } $0 == hdr { print "evidence_platforms = [\"os=Linux fs=ext4\"]" }' "$cfg" > "$cfg.new"
    mv "$cfg.new" "$cfg"
    [ "$(grep -c '^evidence_platforms = ' "$cfg")" -eq 1 ]
}
# _side1122: a commit HEAD does not contain (parentless), for the "behind" crossing.
_side1122() { git -C "$SOURCE_DIR" commit-tree "$HEAD_SHA^{tree}" -m side; }
_pe1122() { run --separate-stderr "$DEVAGENT_ROOT/scripts/preship-evidence.sh" "$TEST_PROJECT" Issue-1 "$@"; }
# _case1122 <name>: build one case's fixture and set CASE_ARGS (its attestation flags).
_case1122() {
    CASE_ARGS=()
    case "$1" in
        tree-absent)      _art1122 "$F1122" '(no-origin)' ;;
        upstream-absent)  _art1122 here '(unreachable)' ;;
        both-absent)      _art1122 "$F1122" '(unreachable)' ;;
        tree-dirty)       _art1122 "$F1122" '(no-origin)' yes ;;
        tree-platform)    _declare1122; _art1122 "$F1122" '(no-origin)' no "$P1122" ;;
        platform)         _declare1122; _art1122 here '(no-origin)' no "$P1122" ;;
        no-artifact)      _art1122 here '(no-origin)'; rm "$DEVDOC_DIR/Issue-1/analysis/2026-07-09-suite-count.txt" ;;
        match)            _art1122 here '(no-origin)' ;;
        no-block)         _declare1122; _art1122 here '(no-origin)' no "$P1122"
                          { echo '## Summary'; echo 'no evidence block here'; } > "$DEVDOC_DIR/Issue-1/mr.md" ;;
        refuted-tree)     _art1122 "$F1122" '(no-origin)'; CASE_ARGS=(--attest-tree "head=$BASELINE dirty=no path=$F1122") ;;
        attest-dirty)     _art1122 "$F1122" '(no-origin)'; CASE_ARGS=(--attest-tree "head=$HEAD_SHA dirty=yes path=$F1122") ;;
        refuted-upstream) _art1122 here '(unreachable)'; CASE_ARGS=(--attest-upstream "head=$BASELINE upstream=(unpushed)") ;;
        behind)           _art1122 here '(unreachable)'; CASE_ARGS=(--attest-upstream "head=$HEAD_SHA upstream=$(_side1122)") ;;
        *) echo "unknown case $1" >&2; return 1 ;;
    esac
}

# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
@test "#1122: --attestable-exit: TREE absent → rc 4, naming TREE UNATTESTED" {
    _case1122 tree-absent
    _pe1122 --attestable-exit
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"  - TREE UNATTESTED — the artifact records tree '$F1122'"* ]]
    [ "$(grep -c '^  - ' <<<"$stderr")" -eq 1 ]
}

@test "#1122: --attestable-exit: UPSTREAM absent → rc 4, naming UPSTREAM UNATTESTED" {
    _case1122 upstream-absent
    _pe1122 --attestable-exit
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"  - UPSTREAM UNATTESTED — the artifact records upstream: (unreachable)"* ]]
    [ "$(grep -c '^  - ' <<<"$stderr")" -eq 1 ]
}

@test "#1122: --attestable-exit: TREE and UPSTREAM both absent → rc 4, both named" {
    _case1122 both-absent
    _pe1122 --attestable-exit
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"  - TREE UNATTESTED — "* ]]
    [[ "$stderr" == *"  - UPSTREAM UNATTESTED — "* ]]
    [ "$(grep -c '^  - ' <<<"$stderr")" -eq 2 ]
}

@test "#1122: --attestable-exit: TREE absent plus a dirty artifact → rc 1" {
    _case1122 tree-dirty
    _pe1122 --attestable-exit
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"  - TREE UNATTESTED — "* ]]
    [[ "$stderr" == *"dirty"* ]]
    [ "$(grep -c '^  - ' <<<"$stderr")" -eq 2 ]
}

@test "#1122: --attestable-exit: TREE absent beside PLATFORM UNATTESTED → rc 1, both tags on stderr" {
    _case1122 tree-platform
    _pe1122 --attestable-exit
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"  - TREE UNATTESTED — "* ]]
    [[ "$stderr" == *"PLATFORM UNATTESTED"* ]]
}

@test "#1122: --attestable-exit: PLATFORM UNATTESTED alone → rc 1" {
    _case1122 platform
    _pe1122 --attestable-exit
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"PLATFORM UNATTESTED"* ]]
    [[ "$stderr" != *"TREE UNATTESTED"* ]]
    [[ "$stderr" != *"UPSTREAM UNATTESTED"* ]]
}

@test "#1122: --attestable-exit: no artifact → rc 1, naming the missing artifact" {
    _case1122 no-artifact
    _pe1122 --attestable-exit
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"no suite-count artifact"* ]]
}

@test "#1122: --attestable-exit: a match → rc 0; --attestable-exit=x is an unknown option → rc 1" {
    _case1122 match
    _pe1122 --attestable-exit
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"preship-evidence: PASS"* ]]
    _pe1122 --attestable-exit=x
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"unknown option '--attestable-exit=x'"* ]]
}

@test "#1122: --attestable-exit: the #149 exit → rc 1 with its own message, never an unbound variable" {
    _case1122 no-block
    _pe1122 --attestable-exit
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"mr.md has no '## Evidence' block, and"* ]]
    [[ "$stderr" != *"unbound variable"* ]]
}

@test "#1122: --attestable-exit crossing: a refuted --attest-tree (wrong head) → rc 1, the entry starts with its tag" {
    _case1122 refuted-tree
    _pe1122 --attestable-exit "${CASE_ARGS[@]}"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"  - TREE UNATTESTED — --attest-tree names head $BASELINE"* ]]
}

@test "#1122: --attestable-exit crossing: an --attest-tree reporting dirty=yes → rc 1, the entry starts with its tag" {
    _case1122 attest-dirty
    _pe1122 --attestable-exit "${CASE_ARGS[@]}"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"  - TREE UNATTESTED — --attest-tree reports dirty=yes"* ]]
}

@test "#1122: --attestable-exit crossing: a refuted --attest-upstream (wrong head) → rc 1, the entry starts with its tag" {
    _case1122 refuted-upstream
    _pe1122 --attestable-exit "${CASE_ARGS[@]}"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"  - UPSTREAM UNATTESTED — --attest-upstream names head $BASELINE"* ]]
}

@test "#1122: --attestable-exit crossing: an attested upstream the producing tree is behind → rc 1, the entry starts with its tag" {
    _case1122 behind
    _pe1122 --attestable-exit "${CASE_ARGS[@]}"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"  - UPSTREAM UNATTESTED — --attest-upstream reports origin's"* ]]
    [[ "$stderr" == *"the producing tree is behind"* ]]
}

@test "#1122: --attestable-exit changes the exit only: stderr and stdout byte-equal to the flag-less run; the flag-less rc is today's" {
    # name, flag-less rc (today's, unchanged), with-flag rc
    local row name rc0 rc1 out0 err0
    for row in 'tree-absent 1 4' 'upstream-absent 1 4' 'both-absent 1 4' 'tree-dirty 1 1' \
               'tree-platform 1 1' 'platform 1 1' 'no-artifact 1 1' 'match 0 0' 'no-block 1 1' \
               'refuted-tree 1 1' 'attest-dirty 1 1' 'refuted-upstream 1 1' 'behind 1 1'; do
        read -r name rc0 rc1 <<<"$row"
        _case1122 "$name"
        _pe1122 "${CASE_ARGS[@]+"${CASE_ARGS[@]}"}"
        [ "$status" -eq "$rc0" ] || { echo "$name: flag-less rc $status, want $rc0"; return 1; }
        out0="$output"; err0="$stderr"
        _pe1122 --attestable-exit "${CASE_ARGS[@]+"${CASE_ARGS[@]}"}"
        [ "$status" -eq "$rc1" ] || { echo "$name: with-flag rc $status, want $rc1"; echo "$stderr"; return 1; }
        [ "$stderr" = "$err0" ] || { echo "$name: stderr differs"; diff <(echo "$err0") <(echo "$stderr"); return 1; }
        [ "$output" = "$out0" ] || { echo "$name: stdout differs"; return 1; }
        # Each row starts from a pristine config: undo the rows that declare.
        case "$name" in tree-platform|platform|no-block)
            devagent_config_unset "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.evidence_platforms" ;;   # #335: never sed -i on TOML
        esac
    done
}

@test "#1122: the preship.md evidence line runs as written (Issue-461)" {
    local cmd
    cmd="$(grep -o '`bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" evidence <project> <Issue-N> "$ISSUE_DIR"`' \
        "$DEVAGENT_ROOT/commands/preship.md" | head -1)"
    [ -n "$cmd" ]
    cmd="${cmd//\`/}"; cmd="${cmd//<project>/$TEST_PROJECT}"; cmd="${cmd//<Issue-N>/Issue-1}"
    _case1122 tree-absent
    ISSUE_DIR="$DEVDOC_DIR/Issue-1" TMPDIR="$BATS_TEST_TMPDIR" CLAUDE_PLUGIN_ROOT="$DEVAGENT_ROOT" \
        run --separate-stderr bash -c "$cmd"
    [ "$status" -eq 4 ]                                       # the preflight script passes the checker's 4 through
    [[ "$stderr" == *"TREE UNATTESTED"* ]]
    [[ "$output" == *"evidence rc=4"* ]]
}

# ---- #689: the step-13 stamps ----------------------------------------------------
# analyze-shellcheck.sh stamps the tree it measured (head:, tree:, branch:) above scope:.
# A branch that is not the issue's fails, on the main path and on the #149 no-Evidence
# exit; a head that is not HEAD only warns, on the main path only.
# _s13_st <basename> <head> <branch> [<line after scope:>...]: a stamped shellcheck artifact.
_s13_st() {
    local b="$1" h="$2" br="$3"; shift 3
    _s13 "$b" '=== shellcheck (diff-scoped + untracked) ===' "date: $_D" 'baseline: 0000000' \
        'analyzer: shellcheck 0.11.0' "head: $h  dirty: no" 'tree: /some/tree' "branch: $br" \
        'scope: 0 file(s)' "$@" 'NEW findings: 0 (empty scope)'
}
# _base689: a green main path whose Evidence block already copies the analyzer line.
_base689() { _base677; _ev 'analyzer: shellcheck 0.11.0'; }
_no_block() { printf '%s\n' '## Summary' x > "$DEVDOC_DIR/Issue-1/mr.md"; }
# _other_analysis: the real analyzer, run while the shared checkout is on another branch.
_other_analysis() {
    git checkout -q -b other/9-y
    printf '#!/usr/bin/env bash\necho hi\n' > other_branch_only.sh
    git add other_branch_only.sh; git commit -q -m other
    DEVAGENT_DATE_OVERRIDE=2026-07-10 "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1
    git checkout -q main
    grep -q other_branch_only.sh "$DEVDOC_DIR/Issue-1/analysis/2026-07-10-shellcheck.txt"
}

@test "#689 a real analysis of another branch's tree fails, naming both branches, and the remedy clears it" {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not on PATH: no real producer"
    _base677
    _other_analysis
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"2026-07-10-shellcheck.txt was taken on branch 'other/9-y', but Issue-1's branch is 'main'"* ]]
    [[ "$output" == *"/devagent:analyze $TEST_PROJECT Issue-1"* ]]
    [ "$(_fails)" -eq 1 ]
    # The remedy as printed: the issue's branch is checked out, so re-run step 13's analyzer.
    DEVAGENT_DATE_OVERRIDE=2026-07-10 "$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh" "$TEST_PROJECT" Issue-1
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"#689"* ]]
}

@test "#689 the same artifact with no Evidence block also fails" {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not on PATH: no real producer"
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    _other_analysis
    _no_block
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"was taken on branch 'other/9-y', but Issue-1's branch is 'main'"* ]]
    [[ "$output" != *"WARN — mr.md has no"* ]]
}

@test "#689 a detached or a missing branch: line fails" {
    _base689
    _s13_st "$_D-shellcheck.txt" "$HEAD_SHA" '(detached)'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"was taken on branch '(detached)', but Issue-1's branch is 'main'"* ]]
    # Deleting the one line is no pass while the header still carries another stamp.
    grep -v '^branch:' "$DEVDOC_DIR/Issue-1/analysis/$_D-shellcheck.txt" > "$DEVAGENT_TMP/a"
    mv "$DEVAGENT_TMP/a" "$DEVDOC_DIR/Issue-1/analysis/$_D-shellcheck.txt"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"was taken on branch '(none)'"* ]]
}

@test "#689 an ancestor head warns with the commit count and passes" {
    _base689
    _s13_st "$_D-shellcheck.txt" "$BASELINE" main
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARNING: preship-evidence: step-13 artifact $_D-shellcheck.txt measured head $BASELINE, which is an ancestor of HEAD $HEAD_SHA (1 commit(s) since)"* ]]
    [[ "${lines[-1]}" == "preship-evidence: PASS"* ]]
}

@test "#689 a head outside HEAD's history warns and passes" {
    _base689
    _s13_st "$_D-shellcheck.txt" "$(_side1122)" main
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"which is outside the history of HEAD $HEAD_SHA (a rebase or amend after step 13)"* ]]
}

@test "#689 a head this tree is behind, or does not hold, warns and says which" {
    _base689
    _s13_st "$_D-shellcheck.txt" "$(git commit-tree 'HEAD^{tree}' -p HEAD -m child)" main
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"which is ahead of HEAD $HEAD_SHA (this checking tree is behind the analyzed commit)"* ]]
    [[ "$output" != *"rebase"* ]]
    local h
    # HEAD and a hex-named branch would resolve if they reached git; only a full id may.
    git branch beef
    for h in 0123456789abcdef0123456789abcdef01234567 --help HEAD beef; do
        _s13_st "$_D-shellcheck.txt" "$h" main
        _run
        [ "$status" -eq 0 ]
        [[ "$output" == *"measured head $h, which is not a commit in this checking tree"* ]]
    done
}

@test "#689 guard: a branch: line after scope: is not a stamp" {
    _base689
    _s13_st "$_D-shellcheck.txt" "$HEAD_SHA" main 'branch: other/9-y' 'head: 0000000'
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"other/9-y"* ]]
    [[ "$output" != *"#689"* ]]
    # The first stamp of a kind wins, so only an unstamped header shows where reading stops.
    _s13 "$_D-shellcheck.txt" '=== shellcheck (diff-scoped + untracked) ===' "date: $_D" 'baseline: 0000000' \
        'analyzer: shellcheck 0.11.0' 'scope: 1 file(s)' '  tool.sh' 'shellcheck: exit=1' \
        'branch: other/9-y' 'head: 0000000' 'total findings in scoped files: 1' 'NEW findings: 0 (x)'
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"#689"* ]]
}

@test "#689 a CRLF artifact's stamps read the same" {
    _base689
    local f="$DEVDOC_DIR/Issue-1/analysis/$_D-shellcheck.txt"
    _s13_st "$_D-shellcheck.txt" "$HEAD_SHA" main
    sed 's/$/\r/' "$f" > "$DEVAGENT_TMP/a"; mv "$DEVAGENT_TMP/a" "$f"
    [ "$(_cr_count "$f")" -eq "$(wc -l < "$f")" ]
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"#689"* ]]
}

@test "#689 a stamped artifact with no recorded branch fails on both exits" {
    local leg
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch ""
    _base689
    _s13_st "$_D-shellcheck.txt" "$HEAD_SHA" main
    for leg in main no-block; do
        echo "leg: $leg"
        [ "$leg" = main ] || _no_block
        _run
        [ "$status" -eq 1 ]
        [[ "$output" == *"no branch is recorded in state for Issue-1, so the branch 'main' of step-13 artifact $_D-shellcheck.txt cannot be checked"*"(/devagent:branch writes it when it creates the branch)"* ]]
    done
}

@test "#689 guard: a matching stamp, a static artifact and the #149 exit's old head print nothing new" {
    _base689
    _s13_st "$_D-shellcheck.txt" "$HEAD_SHA" main
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"#689"* ]]
    # Static and sanitizer headers are #921's: no line of theirs is a stamp yet.
    _s13 "$_D-static.txt" "head: $BASELINE  dirty: no" 'branch: other/9-y' 'Base ref: x'
    _s13 "$_D-asan.txt" '=== asan ===' 'analyzer: shellcheck 0.11.0' "head: $BASELINE  dirty: no" 'branch: other/9-y'
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"#689"* ]]
    _s13_st "$_D-shellcheck.txt" "$BASELINE" main
    _no_block
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARN — mr.md has no"* ]]
    [[ "$output" != *"#689"* ]]
}

@test "#689 --attestable-exit gives 1 for a step-13 branch mismatch" {
    _case1122 tree-absent
    _s13_st "$_D-shellcheck.txt" "$HEAD_SHA" other/9-y
    _pe1122 --attestable-exit
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"TREE UNATTESTED"* ]]
    [[ "$stderr" == *"was taken on branch 'other/9-y'"* ]]
}

@test "#689 an unreadable newest shellcheck artifact fails the #149 exit, after the older refusals" {
    if [ "$(id -u)" -eq 0 ]; then skip "root reads anything"; fi
    local f="$DEVDOC_DIR/Issue-1/analysis/$_D-shellcheck.txt" n
    _case1122 no-block                                   # a declared platform it does not match
    _s13_st "$_D-shellcheck.txt" "$HEAD_SHA" main
    chmod 000 "$f"
    if [ -r "$f" ]; then chmod 644 "$f"; skip "chmod is a no-op on this filesystem"; fi
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"mr.md has no '## Evidence' block, and"*"PLATFORM UNATTESTED"*"cannot read step-13 artifact $f"* ]]
    n="$(_fails)"
    [ "$n" -eq 3 ]
    # Nothing declared: the unreadable file is the only entry.
    devagent_config_unset "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.evidence_platforms"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"cannot read step-13 artifact $f"* ]]
    [ "$(_fails)" -eq 1 ]
    # The pytest: (error) refusal still comes first.
    _artifact_raw "1/1 notok=0" "(error)"
    _run
    chmod 644 "$f"
    [ "$status" -eq 1 ]
    [[ "$output" == *"pytest: (error)"* ]]
    [[ "$output" != *"cannot read step-13 artifact"* ]]
}

# ---- #692: an unfinished shellcheck scan is refused, and stamps are header-only --------

@test "a findings line whose path starts analyzer: is not counted (#692)" {
    local hit='analyzer:x.sh:2:1: warning: Use cd ... || exit [SC2164]'
    _base677
    _s13 "$_D-shellcheck.txt" '=== shellcheck (diff-scoped + untracked) ===' "date: $_D" 'baseline: 0000000' \
        'analyzer: shellcheck 0.11.0' 'scope: 1 file(s)' '  analyzer:x.sh' 'shellcheck: exit=1' \
        'total findings in scoped files: 1' 'NEW findings: 1 (x)' "$hit" '-- review before the commit gate'
    _ev 'analyzer: shellcheck 0.11.0'
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"omitted"* ]]
    # The findings line copied into the block has nothing to back it.
    _ev "$hit"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"not backed: mr.md has '$hit'"* ]]
    [ "$(_fails)" -eq 1 ]
}

# _failed692 <basename> [<line after the status>...] - what analyze-shellcheck.sh leaves
# when the scan itself fails (#675). _clean692 <basename> - a finished scan.
_failed692() {
    local b="$1"; shift
    _s13 "$b" '=== shellcheck (diff-scoped + untracked) ===' "date: ${b%-shellcheck.txt}" 'baseline: 0000000' \
        'analyzer: shellcheck 0.11.0' 'scope: 1 file(s)' '  tool.sh' 'shellcheck: exit=3' "$@" \
        'unrecognized option `--bogus'"'"
}
_clean692() {
    _s13 "$1" '=== shellcheck (diff-scoped + untracked) ===' "date: ${1%-shellcheck.txt}" 'baseline: 0000000' \
        'analyzer: shellcheck 0.11.0' 'scope: 1 file(s)' '  tool.sh' 'shellcheck: exit=0' \
        'total findings in scoped files: 0' 'NEW findings: 0 (x)'
}
_warnings692() { grep -c 'WARNING' <<<"$output" || true; }

@test "a newest failed-scan shellcheck artifact fails beside an older clean one (#692)" {
    _set_analyze shellcheck
    _base677
    _clean692 "$_D1-shellcheck.txt"
    _failed692 "$_D-shellcheck.txt"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"step-13 artifact $_D-shellcheck.txt is not a completed scan: it records 'shellcheck: exit=3' (#692)"* ]]
    [[ "$output" == *"/devagent:analyze $TEST_PROJECT Issue-1"* ]]
    [[ "$output" == *'set analyze = "none" in '"[project.$TEST_PROJECT]"* ]]
    [ "$(_fails)" -eq 1 ]
}

@test "an Evidence stamp copied from an incomplete artifact fails as not backed (#692)" {
    _set_analyze shellcheck
    _base677
    _failed692 "$_D-shellcheck.txt"
    _ev 'analyzer: shellcheck 0.11.0'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a completed scan"* ]]
    [[ "$output" == *"Evidence analyzer line not backed"* ]]
    [[ "$output" != *"omitted"* ]]
    [ "$(_fails)" -eq 2 ]
}

@test "a newest shellcheck artifact with exit=1 and no count lines fails as truncated (#692)" {
    local head=('analyzer: shellcheck 0.11.0' 'scope: 1 file(s)' '  tool.sh' 'shellcheck: exit=1')
    _set_analyze shellcheck
    _base677
    _s13 "$_D-shellcheck.txt" "${head[@]}"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a completed scan: it has no count lines (#692)"* ]]
    [ "$(_fails)" -eq 1 ]
    # The analyzer's own marker is quoted when it is there.
    _s13 "$_D-shellcheck.txt" "${head[@]}" 'shellcheck: aborted (git diff -U0)'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"it has no count lines ('shellcheck: aborted (git diff -U0)') (#692)"* ]]
    # As the first status line it is quoted once, as the status.
    _s13 "$_D-shellcheck.txt" "${head[@]:0:3}" 'shellcheck: aborted (mktemp)'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"it records 'shellcheck: aborted (mktemp)' (#692)"* ]]
}

@test "the order of a shellcheck artifact's lines decides completion (#692)" {
    local head=('analyzer: shellcheck 0.11.0' 'scope: 1 file(s)' '  tool.sh') counts='NEW findings: 0 (x)'
    _set_analyze shellcheck
    _base677
    # The analyzer died after its counts were written.
    _s13 "$_D-shellcheck.txt" "${head[@]}" 'shellcheck: exit=1' "$counts" 'shellcheck: aborted (count lines)'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"it records 'shellcheck: aborted (count lines)' after its count lines (#692)"* ]]
    # Counts above the status line are not that scan's.
    _s13 "$_D-shellcheck.txt" "${head[@]}" "$counts" 'shellcheck: exit=1'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"it has no count lines (#692)"* ]]
    # Counts with neither a scope: nor a status line above them.
    _s13 "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0' "$counts"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"it has no count lines (#692)"* ]]
}

@test "a newest failed-scan shellcheck artifact fails with no ## Evidence block (#692)" {
    _set_analyze shellcheck
    _artifact "$HEAD_SHA" no 100 100 0 20 0
    _no_block
    _failed692 "$_D-shellcheck.txt"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"$_D-shellcheck.txt is not a completed scan"* ]]
    [[ "$output" != *"WARN — mr.md has no"* ]]
    [ "$(_fails)" -eq 1 ]
}

@test "a failed-arm artifact echoing a column-0 NEW findings: line still fails (#692)" {
    _set_analyze shellcheck
    _base677
    _failed692 "$_D-shellcheck.txt" 'NEW findings: 0 (echoed by a stderr line)'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"it records 'shellcheck: exit=3'"* ]]
}

@test "a completed artifact with an untracked (whole-file scope) line passes (#692)" {
    # Green before #692 by design, with #689's three stamp lines in the header.
    _set_analyze shellcheck
    _base677
    _s13 "$_D-shellcheck.txt" '=== shellcheck (diff-scoped + untracked) ===' "date: $_D" 'baseline: 0000000' \
        'analyzer: shellcheck 0.11.0' "head: $HEAD_SHA  dirty: no" 'tree: /some/tree' 'branch: main' \
        'scope: 1 file(s)' '  new.sh' 'untracked (whole-file scope): new.sh' 'shellcheck: exit=1' \
        'total findings in scoped files: 1' 'NEW findings: 1 (x)' 'new.sh:2:1: warning: x [SC2164]' \
        '-- review before the commit gate'
    _ev 'analyzer: shellcheck 0.11.0'
    _run
    [ "$status" -eq 0 ]
    [ "$(_warnings692)" -eq 0 ]
}

@test "a pre-#675 artifact with counts and no shellcheck: line still passes (#692)" {
    # Green before #692 by design.
    _set_analyze shellcheck
    _base677
    _s13 "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0' 'scope: 1 file(s)' '  tool.sh' \
        'total findings in scoped files: 0' 'NEW findings: 0 (x)'
    _ev 'analyzer: shellcheck 0.11.0'
    _run
    [ "$status" -eq 0 ]
    [ "$(_warnings692)" -eq 0 ]
}

@test "analyze = none downgrades a newest failed-scan shellcheck artifact to one warning (#692)" {
    _set_analyze none
    _base677
    _clean692 "$_D1-shellcheck.txt"
    _failed692 "$_D-shellcheck.txt"
    _run
    [ "$status" -eq 0 ]
    [ "$(_warnings692)" -eq 1 ]
    [[ "$output" == *"step-13 artifact $_D-shellcheck.txt is not a completed scan"*"analyzer family is 'none', not shellcheck"* ]]
}

@test "analyze = cmake does not judge a stale shellcheck artifact (#692)" {
    local leg
    _base677
    _failed692 "$_D-shellcheck.txt"
    for leg in absent cmake; do
        [ "$leg" = absent ] || _set_analyze cmake
        _run
        [ "$status" -eq 0 ]
        [[ "$output" == *"It is set aside, because this project's analyzer family is 'cmake'"* ]]
        [[ "$output" != *"omitted"* ]]
    done
}

@test "a set-aside artifact is not judged by its branch or head (#692)" {
    local leg
    _set_analyze none
    _base677
    _s13 "$_D-shellcheck.txt" 'analyzer: shellcheck 0.11.0' "head: $BASELINE  dirty: no" 'tree: /some/tree' \
        'branch: other/9-y' 'scope: 1 file(s)' '  tool.sh' 'shellcheck: exit=3'
    for leg in main no-block; do
        echo "leg: $leg"
        [ "$leg" = main ] || _no_block
        _run
        [ "$status" -eq 0 ]
        [ "$(_warnings692)" -eq 1 ]
        [[ "$output" == *"$_D-shellcheck.txt is not a completed scan"* ]]
        [[ "$output" != *"other/9-y"* ]]
    done
}

@test "--attestable-exit gives 1 for an incomplete scan (#692)" {
    _case1122 tree-absent
    _set_analyze shellcheck
    _failed692 "$_D-shellcheck.txt"
    _pe1122 --attestable-exit
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"TREE UNATTESTED"* ]]
    [[ "$stderr" == *"is not a completed scan"* ]]
}

@test "an artifact cut off inside its header fails (#692)" {
    _set_analyze shellcheck
    _base677
    _s13 "$_D-shellcheck.txt" '=== shellcheck (diff-scoped + untracked) ===' "date: $_D"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"$_D-shellcheck.txt is not a completed scan: it has no count lines (#692)"* ]]
}

@test "an unknown or unreadable analyze value does not downgrade an incomplete scan (#692)" {
    local cfg="$HOME/.claude/devagent/config.toml"
    _base677
    _failed692 "$_D-shellcheck.txt"
    _set_analyze shelcheck
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"(analyze is 'shelcheck', which is not a known family)"* ]]
    [[ "$output" != *"set aside"* ]]
    devagent_config_unset "$cfg" "project.$TEST_PROJECT.analyze"
    printf '\n[project.%s.analyze]\nmode = "none"\n' "$TEST_PROJECT" >> "$cfg"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"(the analyze key cannot be read)"* ]]
    [[ "$output" != *"set aside"* ]]
}

@test "a real failed shellcheck re-run is refused at preship until a clean re-run (#692 e2e)" {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not on PATH: no real producer"
    local cl="$DEVDOC_DIR/Issue-1/checklist.md" an="$DEVDOC_DIR/Issue-1/analysis" head stamp
    _analyze692() { DEVAGENT_DATE_OVERRIDE="$1" run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1; }
    _set_analyze shellcheck
    printf '#!/usr/bin/env bash\necho ok\n' > clean.sh
    git add clean.sh; git commit -q -m clean
    head="$(git rev-parse HEAD)"
    _artifact "$head" no 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ $head" 2
    # 1. A clean run, its stamp pasted.
    _analyze692 2026-07-10
    [ "$status" -eq 0 ]
    assert_step "$cl" 13 x analyze
    stamp="$(grep '^analyzer: ' "$an/2026-07-10-shellcheck.txt")"
    _ev "$stamp"
    _run
    [ "$status" -eq 0 ]
    # 2. A failed re-run reopens the step.
    SHELLCHECK_OPTS=--bogus _analyze692 2026-07-11
    [ "$status" -ne 0 ]
    assert_step "$cl" 13 ' ' analyze
    # 3. Preship refuses it by name, the clean older artifact notwithstanding.
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"step-13 artifact 2026-07-11-shellcheck.txt is not a completed scan: it records 'shellcheck: exit=3'"* ]]
    # 4. The first printed remedy: re-run step 13.
    _analyze692 2026-07-12
    [ "$status" -eq 0 ]
    assert_step "$cl" 13 x analyze
    _run
    [ "$status" -eq 0 ]
    # 5. The second: analyze = "none", with the stamp gone from the Evidence block.
    SHELLCHECK_OPTS=--bogus _analyze692 2026-07-13
    [ "$status" -ne 0 ]
    _set_analyze none
    _analyze692 2026-07-13
    [ "$status" -eq 0 ]
    assert_step "$cl" 13 '-' analyze
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"not backed: mr.md has '$stamp'"* ]]
    _mr "100/100 bats, 20 pytest @ $head" 2
    _run
    [ "$status" -eq 0 ]
    [[ "$output" == *"2026-07-13-shellcheck.txt is not a completed scan"*"set aside"* ]]
}

@test "a real unreadable shellcheck scan is refused at preship (#695 e2e)" {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not on PATH: no real producer"
    local cl="$DEVDOC_DIR/Issue-1/checklist.md" an="$DEVDOC_DIR/Issue-1/analysis" head real
    _set_analyze shellcheck
    printf '#!/usr/bin/env bash\ncd /new\n' > clean.sh
    git add clean.sh; git commit -q -m clean
    head="$(git rev-parse HEAD)"
    _artifact "$head" no 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ $head" 2
    # Shellcheck dies while writing: half its output, a message on stderr, exit 1.
    real="$(command -v shellcheck)"
    cat > "$DEVAGENT_STUB_BIN/shellcheck" <<STUB
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || exec "$real" "\$@"
"$real" "\$@" | head -c 40
echo "hPutChar: invalid argument" >&2
exit 1
STUB
    chmod +x "$DEVAGENT_STUB_BIN/shellcheck"
    DEVAGENT_DATE_OVERRIDE=2026-07-10 run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    assert_step "$cl" 13 ' ' analyze
    _ev "$(grep '^analyzer: ' "$an/2026-07-10-shellcheck.txt")"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"step-13 artifact 2026-07-10-shellcheck.txt is not a completed scan: it records 'shellcheck: exit=1, output unreadable'"* ]]
}

# --- the flake8 leg's stamp and failure, through the real analyzer (#1066) ------------

# _python_head: a head that changes a shell file and a Python file, with a suite record.
_python_head() {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not on PATH: no real producer"
    _set_analyze shellcheck
    load 'lib/flake8-stub'
    printf '#!/usr/bin/env bash\necho a\n' > clean.sh
    printf 'x = 1\n' > m.py
    git add clean.sh m.py; git commit -q -m python
    head="$(git rev-parse HEAD)"
    _artifact "$head" no 100 100 0 20 0
    _mr "100/100 bats, 20 pytest @ $head" 3
}

@test "the flake8 stamp of a real artifact is backed at preship, found or not (#1066 e2e)" {
    local head stamp art="$DEVDOC_DIR/Issue-1/analysis/2026-07-10-shellcheck.txt" found
    _python_head
    for found in 'flake8 7.3.0' 'flake8 not run (not found on PATH)'; do
        if [ "$found" = 'flake8 7.3.0' ]; then
            _stub_flake8 1 m.py 1 1 'E1 x'
        else
            load 'lib/doctor-harness'
            curated_path_without flake8
        fi
        DEVAGENT_DATE_OVERRIDE=2026-07-10 run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
        [ "$status" -eq 0 ]
        [ "$(grep -c '^analyzer: ' "$art")" -eq 2 ]
        grep -qxF "analyzer: $found" "$art"
        _mr "100/100 bats, 20 pytest @ $head" 3
        while IFS= read -r stamp; do _ev "$stamp"; done < <(grep '^analyzer: ' "$art")
        _run
        [ "$status" -eq 0 ]
        [[ "$output" != *"omitted"* ]]
        # Left out of the MR, it is named.
        _mr "100/100 bats, 20 pytest @ $head" 3
        _ev "$(grep '^analyzer: shellcheck' "$art")"
        _run
        [ "$status" -eq 0 ]
        [[ "$output" == *"Evidence analyzer line omitted"*"analyzer: $found"* ]]
    done
}

@test "a real artifact of a Python-only change passes preship (#1066 e2e)" {
    # No shell file, so no `shellcheck:` line: its count line follows `scope:`.
    local head stamp art="$DEVDOC_DIR/Issue-1/analysis/2026-07-10-shellcheck.txt"
    _python_head
    git rm -q clean.sh; git commit -q -m 'python only'
    head="$(git rev-parse HEAD)"
    _artifact "$head" no 100 100 0 20 0
    _stub_flake8 1 m.py 1 1 'E1 x'
    DEVAGENT_DATE_OVERRIDE=2026-07-10 run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    run grep -c '^shellcheck: ' "$art"
    [ "$status" -eq 1 ]
    grep -q '^NEW findings: 1 ' "$art"
    _mr "100/100 bats, 20 pytest @ $head" 2
    while IFS= read -r stamp; do _ev "$stamp"; done < <(grep '^analyzer: ' "$art")
    _run
    [ "$status" -eq 0 ]
    [[ "$output" != *"omitted"* ]]
}

@test "a real failed flake8 scan is refused at preship (#1066 e2e)" {
    local head
    _python_head
    _stub_flake8 2
    DEVAGENT_DATE_OVERRIDE=2026-07-10 run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"step-13 artifact 2026-07-10-shellcheck.txt is not a completed scan: it has no count lines"* ]]
}
