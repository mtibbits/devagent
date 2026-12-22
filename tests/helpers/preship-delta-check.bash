# tests/helpers/preship-delta-check.bash - #1241: the delta-check legs' fixture.
# shellcheck disable=SC2034,SC2154  # the variables are read by the bats files that load this helper; $status, $output and $stderr are set by bats `run`
# It holds the fixture and the one helper every leg goes through, pdc_run.
# Loaded by tests/preship-delta-check{,-rules,-exits}.bats; a later test file that needs a delta
# run checked (the agent's rendered example) loads it too.
#
#   setup() { devagent_test_setup; pdc_setup; }
#
# pdc_setup makes the test project's SOURCE_DIR a branch feat/1-x with the
# files the fixtures under tests/fixtures/preship-delta/check-*.md name, and
# opts the project in. A test may commit more files before pdc_run.
#
# pdc_run <bound fixture> <artifact fixture> [delta-check args] runs, in the
# order commands/preship.md has (intent.md answer Q1):
#   a passing preship of HEAD on <bound fixture>: the real pin, verdict, record;
#   pdc_move, the commit that moves the head (a test may redefine it);
#   the next run: the real pin, `supersede`, `mode` (must print delta and the
#   bound report's path), <artifact fixture> written as preship.md, the rung-6
#   lint (must exit 0), pdc_before_check when the test defines it, and last
#   `delta-check` under `run --separate-stderr`, so the test reads $status,
#   $output and $stderr.
# Both fixtures are templates: @VH@ is the head the first run verified (the
# bound report's Pinned head), @PIN@ the moved head's pin, @ORIG@ the SHA
# PDC_ORIG (the first run of an entry the bound report itself carried).
# It sets VH, PIN, PDC_BOUND_REL (where supersede put the bound report) and
# PDC_LOG_LINES (the log's line count before delta-check ran), and leaves a
# copy of the rendered artifact at PDC_ARTIFACT.
# The caller sets bats_require_minimum_version 1.5.0.

# #338: every loaded setup layer sources the hermetic-env guard (pins / git config / TZ / locale).
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hermetic-env.bash"
# shellcheck source=tests/helpers/preship-delta-env.bash
. "$(dirname "${BASH_SOURCE[0]}")/preship-delta-env.bash"

pdc_setup() {
    pd_env
    PDC_FIX="$DEVAGENT_ROOT/tests/fixtures/preship-delta"
    PDC_ORIG=89abcdef0123456789abcdef0123456789abcdef
    PDC_ARTIFACT="$DEVAGENT_TMP/artifact.md"
    ( cd "$SOURCE_DIR" \
      && git checkout -q -b feat/1-x \
      && mkdir -p src tests docs tools \
      && printf '@test "keeps its state" { true; }\n' > tests/keep.bats \
      && printf '@test "moves" { true; }\n' > tests/moves.bats \
      && printf '@test "drops" { true; }\n' > tests/gone.bats \
      && echo tool > src/tool.sh && echo other > src/other.sh \
      && echo guide > docs/guide.md \
      && echo one > src/wbs-parser.py && echo two > tools/wbs-parser.py \
      && git add -A && git commit -q -m f1 )
    pd_state
}

# pdc_move: the commit between the two runs. It changes tests/moves.bats and
# src/other.sh, removes tests/gone.bats and adds src/fix.sh.
pdc_move() {
    ( cd "$SOURCE_DIR" \
      && printf '@test "moves" { false; }\n' > tests/moves.bats \
      && echo changed > src/other.sh && echo fix > src/fix.sh \
      && git rm -q tests/gone.bats \
      && git add -A && git commit -q -m fix )
}

# pdc_render <template> <out>: the fixture with its tokens filled in.
pdc_render() {
    sed -e "s/@VH@/${VH:-}/g" -e "s/@PIN@/${PIN:-}/g" -e "s/@ORIG@/$PDC_ORIG/g" "$1" > "$2"
}

pdc_run() {
    local bound="$1" artifact="$2"
    shift 2
    PIN=""
    pd_pvh pin >/dev/null || return 1
    VH="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    pdc_render "$bound" "$ISSUE_DIR/preship.md"
    pd_pvh verdict >/dev/null || return 1
    pd_pvh record >/dev/null || return 1
    pdc_move || return 1
    pd_pvh pin >/dev/null || return 1
    PIN="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    DEVAGENT_TIME_OVERRIDE=101112 bash "$PF" supersede "$TEST_PROJECT" Issue-1 "$ISSUE_DIR" >/dev/null || return 1
    PDC_BOUND_REL="analysis/2026-07-09-101112-preship-superseded.md"
    run --separate-stderr bash "$PF" mode "$TEST_PROJECT" Issue-1 "$ISSUE_DIR"
    if [ "$status" -ne 0 ] || [ "$output" != "delta"$'\n'"report $PDC_BOUND_REL" ]; then
        printf 'pdc_run: mode did not choose delta (exit %s):\n%s\n%s\n' "$status" "$output" "$stderr"
        return 1
    fi
    pdc_render "$artifact" "$ISSUE_DIR/preship.md"
    cp "$ISSUE_DIR/preship.md" "$PDC_ARTIFACT"
    run bash "$DEVAGENT_ROOT/scripts/dispatch-lint.sh" "$ISSUE_DIR/preship.md" subagent --class preship
    if [ "$status" -ne 0 ]; then
        printf 'pdc_run: dispatch-lint rejected the artifact (exit %s):\n%s\n' "$status" "$output"
        return 1
    fi
    if declare -F pdc_before_check >/dev/null; then pdc_before_check || return 1; fi
    PDC_LOG_LINES="$(wc -l < "$CL")"
    run --separate-stderr bash "$PF" delta-check "$TEST_PROJECT" Issue-1 "$ISSUE_DIR" "$@"
}
