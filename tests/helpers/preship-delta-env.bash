# shellcheck shell=bash
# shellcheck disable=SC2034  # the variables are read by the files that load this helper
# tests/helpers/preship-delta-env.bash - #1241: what the two delta fixtures share.
# Loaded by tests/helpers/preship-delta.bash (`mode`) and
# tests/helpers/preship-delta-check.bash (`delta-check`), after helpers/common.
# Each keeps its own repo contents and runs, in this order:
#   devagent_test_setup; pd_env; <the repo, on branch feat/1-x>; pd_state

# #338: every loaded setup layer sources the hermetic-env guard (pins / git config / TZ / locale).
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hermetic-env.bash"

# pd_env: the paths and the pinned date.
pd_env() {
    export CFG="$HOME/.claude/devagent/config.toml"
    export STATE="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    export ISSUE_DIR="$DEVDOC_DIR/Issue-1"
    export CL="$ISSUE_DIR/checklist.md"
    export PVH="$DEVAGENT_ROOT/scripts/preship-verified-head.sh"
    export PF="$DEVAGENT_ROOT/scripts/preship-preflight.sh"
    # supersede's preflight state and the scripts' work files stay in the fixture
    export TMPDIR="$DEVAGENT_TMP/tmp"
    mkdir -p "$TMPDIR"
    export DEVAGENT_DATE_OVERRIDE=2026-07-09
}

# pd_state: the issue's branch and baseline (main), mr.md, and the opt-in.
pd_state() {
    devagent_state_set "$STATE" branch "feat/1-x"
    devagent_state_set "$STATE" baseline_sha "$(git -C "$SOURCE_DIR" rev-parse main)"
    printf '# Issue-1 MR\n\nA change.\n\n## Evidence\nsuite: 1/1 bats\n' > "$ISSUE_DIR/mr.md"
    devagent_config_set_bool "$CFG" "project.$TEST_PROJECT.preship.delta" true
}

# pd_pvh <verb> [args]: the real preship-verified-head.sh, with the issue named.
pd_pvh() { local verb="$1"; shift; bash "$PVH" "$verb" "$TEST_PROJECT" Issue-1 "$@"; }

# _gitwrap <subcommand> <rc>: GITWRAP, a DEVAGENT_GIT that prints nothing and
# exits <rc> for <subcommand>, and is git for every other call.
_gitwrap() {
    GITWRAP="$DEVAGENT_TMP/gitwrap"
    printf '%s\n' '#!/usr/bin/env bash' \
        "for a in \"\$@\"; do [ \"\$a\" != '$1' ] || exit $2; done" \
        'exec git "$@"' > "$GITWRAP"
    chmod +x "$GITWRAP"
}

# _python3_stub <exit>: a python3 that exits <exit>, printing nothing, when it is
# given preship-delta-check.py, and is the real python3 otherwise.
_python3_stub() {
    local real
    real="$(command -v python3)"
    printf '%s\n' '#!/usr/bin/env bash' \
        "case \" \$* \" in *preship-delta-check.py*) exit $1 ;; esac" \
        "exec '$real' \"\$@\"" > "$DEVAGENT_STUB_BIN/python3"
    chmod +x "$DEVAGENT_STUB_BIN/python3"
}
