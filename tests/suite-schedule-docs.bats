#!/usr/bin/env bats
# #1265 Hypotheses 2-4 in the docs the steps execute, the affected-tests rule
# (docs/affected-tests.md) and its citations, and the spec/config/README/changelog
# text. One file holds every home to its claim.

ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
AT="$ROOT/docs/affected-tests.md"

# _has <file> <fixed string>...: every string occurs in <file>, naming the first miss.
_has() {
    local f="$1" s; shift
    for s in "$@"; do
        grep -qF -- "$s" "$f" || { echo "missing from ${f#"$ROOT"/}: $s" >&2; return 1; }
    done
}
# _region <file> <start fixed string> <end fixed string>: lines from the first start
# match up to (not including) the next end match.
_region() {
    awk -v s="$2" -v e="$3" 'index($0, s) { on = 1 } on && !first && index($0, s) { first = 1; print; next }
        on && index($0, e) { exit } on { print }' "$1"
}
# _rhas <region text> <fixed string>...
_rhas() {
    local r="$1" s; shift
    for s in "$@"; do
        grep -qF -- "$s" <<< "$r" || { echo "missing from region: $s" >&2; return 1; }
    done
}

# ---- Task 4: docs/affected-tests.md -------------------------------------------

@test "#1265 affected-tests.md holds the rule" {
    _has "$AT" '^..' 'merge commits' 'basename' 'find' 'scripts/lib/' 'hooks/lib/' \
        'tests/lib/' 'tests/helpers/' 'load' 'stem' 'never triggers a whole-suite run' \
        'empty set' "suite's environment"
}

@test "#1265 affected-tests.md states both log grammars and the empty form" {
    _has "$AT" \
        'affected tests at <sha7>: <test file> [<test file> ...] (<green|red>)' \
        'affected tests at <sha7>: none (not run)' \
        '; affected tests at <sha7>: <test file> [<test file> ...] (<green|red>); whole suite deferred to draftmr (suite_schedule: final-head)'
}

@test "#1265 no step home copies the library rule" {
    _has "$AT" "by the library's stem"
    run grep -rlF "by the library's stem" "$ROOT/commands" "$ROOT/agents" "$ROOT/skills"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}
