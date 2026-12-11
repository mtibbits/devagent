#!/usr/bin/env bats
# #1265 suite_schedule: the shared presence predicate (scripts/lib/suite-presence.sh)
# and the read-only helper scripts/suite-schedule.sh <project> <Issue-N>.
load 'helpers/common'

setup() {
    devagent_test_setup
}
teardown() { devagent_test_teardown; }

# Probe <dir> in a subshell and print "<has_bats>/<has_pytest>".
_probe() {
    ( cd "$1" && . "$DEVAGENT_ROOT/scripts/lib/suite-presence.sh" \
        && suite_presence_probe && printf '%s/%s\n' "$SUITE_HAS_BATS" "$SUITE_HAS_PYTEST" )
}

@test "#1265 presence: bats only" {
    d="$DEVAGENT_TMP/p-bats"; mkdir -p "$d/tests"; : > "$d/tests/a.bats"
    run _probe "$d"
    [ "$status" -eq 0 ]
    [ "$output" = "true/false" ]
}

@test "#1265 presence: nested pytest only" {
    d="$DEVAGENT_TMP/p-py"; mkdir -p "$d/tests/unit"; : > "$d/tests/unit/test_x.py"
    run _probe "$d"
    [ "$status" -eq 0 ]
    [ "$output" = "false/true" ]
}

@test "#1265 presence: none" {
    d="$DEVAGENT_TMP/p-empty"; mkdir -p "$d/tests"
    run _probe "$d"
    [ "$status" -eq 0 ]
    [ "$output" = "false/false" ]
    d2="$DEVAGENT_TMP/p-missing"; mkdir -p "$d2"
    run _probe "$d2"
    [ "$status" -eq 0 ]
    [ "$output" = "false/false" ]
}

@test "#1265 presence: one home" {
    local f
    for f in scripts/run-suite.sh scripts/suite-schedule.sh; do
        grep -q 'suite_presence_probe' "$DEVAGENT_ROOT/$f"
        [ "$(grep -cF 'compgen -G "tests/*.bats"' "$DEVAGENT_ROOT/$f" || true)" -eq 0 ]
        [ "$(grep -cF -- "-name 'test_*.py'" "$DEVAGENT_ROOT/$f" || true)" -eq 0 ]
    done
    # The lib holds both predicates.
    grep -qF 'compgen -G "tests/*.bats"' "$DEVAGENT_ROOT/scripts/lib/suite-presence.sh"
    grep -qF -- "-name 'test_*.py'" "$DEVAGENT_ROOT/scripts/lib/suite-presence.sh"
}

# ---- the helper (Task 3) -------------------------------------------------------
bats_require_minimum_version 1.5.0   # run --separate-stderr

_cfg() { printf '%s' "$HOME/.claude/devagent/config.toml"; }
_st()  { printf '%s' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"; }
_sched() { devagent_config_set "$(_cfg)" "project.$TEST_PROJECT.suite_schedule" "$1"; }
_seed_bats() { ( cd "${1:-$SOURCE_DIR}" && mkdir -p tests && : > tests/a.bats && git add -A && git commit -q -m "bats" ); }
_hs() { run --separate-stderr "$DEVAGENT_ROOT/scripts/suite-schedule.sh" "$@"; }
_ignored() { printf 'suite_schedule: final-head ignored (%s)' "$1"; }

@test "#1265 helper: absent key prints every-commit" {
    _seed_bats
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "every-commit" ]
    [ -z "$stderr" ]
}

@test "#1265 helper: explicit every-commit" {
    _seed_bats; _sched every-commit
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "every-commit" ]
    [ -z "$stderr" ]
}

@test "#1265 helper: final-head with bats and an Evidence template" {
    _seed_bats; _sched final-head
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "final-head" ]
    [ -z "$stderr" ]
}

@test "#1265 helper: ignored on a tree with no bats or pytest" {
    _sched final-head
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "every-commit" ]
    [ "$stderr" = "$(_ignored "no bats or pytest suite in $SOURCE_DIR")" ]
}

@test "#1265 helper: ignored when mr_template has no Evidence block" {
    _seed_bats; _sched final-head
    mkdir -p "$DEVDOC_DIR/templates"; printf '## Summary\nx\n' > "$DEVDOC_DIR/templates/mr_template.md"
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "every-commit" ]
    [ "$stderr" = "$(_ignored "mr_template has no '## Evidence' block: $DEVDOC_DIR/templates/mr_template.md")" ]
}

@test "#1265 helper: an unknown value is refused" {
    _seed_bats; _sched sometimes
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *'suite_schedule must be "every-commit" or "final-head"'* ]]
    [[ "$stderr" == *"(got 'sometimes')"* ]]
    [[ "$stderr" == *"fix [project.$TEST_PROJECT] suite_schedule"* ]]
}

@test "#1265 helper: pytest-only tree counts" {
    _sched final-head
    ( cd "$SOURCE_DIR" && mkdir -p tests/unit && : > tests/unit/test_x.py && git add -A && git commit -q -m py )
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "final-head" ]
}

@test "#1265 helper: source_dir before step 8" {
    _sched final-head
    run grep -c 'worktree_path' "$(_st)"
    [ "$output" = "0" ]
    _hs "$TEST_PROJECT" Issue-1
    [ "$stderr" = "$(_ignored "no bats or pytest suite in $SOURCE_DIR")" ]
    _seed_bats
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "final-head" ]
}

@test "#1265 helper: the recorded worktree from step 8" {
    _sched final-head
    WT="$DEVAGENT_TMP/wt"
    git -C "$SOURCE_DIR" worktree add -q -b wt-branch "$WT" HEAD
    devagent_state_set "$(_st)" "context.Issue-1.worktree_path" "$WT"
    _seed_bats "$SOURCE_DIR"          # source_dir has bats, the worktree has none
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "every-commit" ]
    [ "$stderr" = "$(_ignored "no bats or pytest suite in $WT")" ]
    ( cd "$SOURCE_DIR" && git rm -q -r tests && git commit -q -m "no tests" )
    _seed_bats "$WT"                  # the inverse
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "final-head" ]
}

@test "#1265 helper: an unusable recorded worktree is ignored, not fatal" {
    _seed_bats; _sched final-head
    mkdir -p "$DEVAGENT_TMP/not-a-repo"
    devagent_state_set "$(_st)" "context.Issue-1.worktree_path" "$DEVAGENT_TMP/not-a-repo"
    _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "every-commit" ]
    [[ "$stderr" == "suite_schedule: final-head ignored (could not resolve the issue's tree: "* ]]
    [[ "$stderr" == *"$DEVAGENT_TMP/not-a-repo"* ]]
    [[ "$stderr" != *": )" ]]
    [ "$(printf '%s\n' "$stderr" | wc -l)" -eq 1 ]
}

@test "#1265 helper: writes nothing" {
    _seed_bats; _sched final-head
    _listing() { ( cd "$1" && find . -print0 | sort -z | xargs -0 sha256sum 2>/dev/null; find . | sort ); }
    before="$(_listing "$HOME/.claude"; _listing "$DEVDOC_DIR")"
    _hs "$TEST_PROJECT" Issue-1
    [ "$output" = "final-head" ]
    after="$(_listing "$HOME/.claude"; _listing "$DEVDOC_DIR")"
    [ "$before" = "$after" ]
}

@test "#1265 helper: usage" {
    _hs
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"usage: suite-schedule.sh <project> <Issue-N>"* ]]
    _hs "$TEST_PROJECT" Issue-1 extra
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"usage: suite-schedule.sh <project> <Issue-N>"* ]]
}

@test "#1265 helper: the Evidence predicate is preship's" {
    # Behavioural pair (Issue-585): for one template with the block and one without,
    # the helper's verdict equals preship-evidence.sh's verdict on an mr.md drafted
    # from that template.
    _seed_bats; _sched final-head
    mkdir -p "$DEVDOC_DIR/templates"
    local t="$DEVDOC_DIR/templates/mr_template.md"
    printf '## Summary\nx\n' > "$t"
    cp "$t" "$DEVDOC_DIR/Issue-1/mr.md"
    run "$DEVAGENT_ROOT/scripts/preship-evidence.sh" "$TEST_PROJECT" Issue-1
    [[ "$output" == *"mr.md has no '## Evidence' block"* ]]
    _hs "$TEST_PROJECT" Issue-1
    [ "$output" = "every-commit" ]
    [[ "$stderr" == *"has no '## Evidence' block"* ]]
    printf '## Summary\nx\n## Evidence\nsuite: 1 bats\nfiles: 1 changed\n' > "$t"
    cp "$t" "$DEVDOC_DIR/Issue-1/mr.md"
    run "$DEVAGENT_ROOT/scripts/preship-evidence.sh" "$TEST_PROJECT" Issue-1
    [[ "$output" != *"mr.md has no '## Evidence' block"* ]]
    _hs "$TEST_PROJECT" Issue-1
    [ "$output" = "final-head" ]
    [ -z "$stderr" ]
}

@test "#1265 helper: an unreadable mr_template is ignored with its own reason" {
    [ "$(id -u)" -ne 0 ] || skip "root reads a mode-000 file"
    _seed_bats; _sched final-head
    mkdir -p "$DEVDOC_DIR/templates"; local t="$DEVDOC_DIR/templates/mr_template.md"
    printf '## Evidence\n' > "$t"; chmod 000 "$t"
    _hs "$TEST_PROJECT" Issue-1
    chmod 644 "$t"
    [ "$status" -eq 0 ]
    [ "$output" = "every-commit" ]
    [ "$stderr" = "$(_ignored "mr_template unreadable: $t")" ]
}

@test "#1265 helper: a tree it cannot enter is ignored with its own reason" {
    [ "$(id -u)" -ne 0 ] || skip "root enters a mode-000 directory"
    _seed_bats; _sched final-head
    chmod 000 "$SOURCE_DIR"
    _hs "$TEST_PROJECT" Issue-1
    chmod 755 "$SOURCE_DIR"
    [ "$status" -eq 0 ]
    [ "$output" = "every-commit" ]
    [ "$stderr" = "$(_ignored "could not enter the issue's tree $SOURCE_DIR")" ]
}

@test "#1265 helper: a dead template override warning is forwarded on its own line" {
    _seed_bats; _sched final-head
    TEMPLATE_PATHS_OVERRIDE_mr_template="$DEVAGENT_TMP/missing.md" _hs "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "final-head" ]
    [[ "$stderr" == *"configured override for 'mr_template' not found: $DEVAGENT_TMP/missing.md"* ]]
    [[ "$stderr" != *"final-head ignored"* ]]
}

@test "#1265 helper: a bad issue id is refused only under final-head" {
    _seed_bats
    _hs "$TEST_PROJECT" 'Issue.2'
    [ "$status" -eq 0 ]
    [ "$output" = "every-commit" ]
    _sched final-head
    _hs "$TEST_PROJECT" 'Issue.2'
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"'Issue.2' is not a valid issue id"* ]]
}
