# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154  # the variables are read by the bats files that load this helper; $status, $output and $stderr are set by bats `run`
# tests/helpers/preship-delta.bash — setup and helpers shared by the four test files of
# `preship-preflight.sh mode` (#1241, #1323), split so CI can place them on different
# shards (as #1034 split mergemr.bats). Load it after helpers/common.
#   tests/preship-delta.bats        the delta cases, the change list and the carry list
#   tests/preship-delta-state.bats  full: the opt-in, the state, the verdict, the baselines
#   tests/preship-delta-merge.bats  full: git's merge, mr.md, the change list, the file
#   tests/preship-delta-stamp.bats  the model stamp, the file's life and the interface
#
# Real throwaway git repos, as merge-forward.bats: a bare `origin`, an upstream
# working clone that advances it, and the test project's SOURCE_DIR on the issue
# branch. _passed builds each fixture with the real pin, verdict and record, so
# the record is the scripts' own; _moved then runs the command's order up to the
# decider: pin, supersede (commands/preship.md).

# #338: every loaded setup layer sources the hermetic-env guard (pins / git config / TZ / locale).
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hermetic-env.bash"

setup() {
    devagent_test_setup
    export ORIGIN="$DEVAGENT_TMP/origin.git" UPWC="$DEVAGENT_TMP/upstream-wc"
    export CFG="$HOME/.claude/devagent/config.toml"
    export STATE="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    export ISSUE_DIR="$DEVDOC_DIR/Issue-1"
    export CL="$ISSUE_DIR/checklist.md"
    export PVH="$DEVAGENT_ROOT/scripts/preship-verified-head.sh"
    export PF="$DEVAGENT_ROOT/scripts/preship-preflight.sh"
    # supersede's preflight state and the decider's work files stay in the fixture
    export TMPDIR="$DEVAGENT_TMP/tmp"
    mkdir -p "$TMPDIR"
    export DEVAGENT_DATE_OVERRIDE=2026-07-09
    D="$DEVAGENT_TMP/delta"
    git -c init.defaultBranch=main init -q --bare "$ORIGIN"
    ( cd "$SOURCE_DIR" \
      && printf 'one\ntwo\nthree\n' > shared.txt \
      && git add shared.txt && git commit -q -m shared \
      && git remote add origin "$ORIGIN" \
      && git push -q origin main \
      && git fetch -q origin \
      && git checkout -q -b feat/1-x \
      && mkdir src tests \
      && printf '@test "keeps its state" { true; }\n' > tests/keep.bats \
      && printf '@test "moves" { true; }\n' > tests/moves.bats \
      && echo tool > src/tool.sh && echo other > src/other.sh \
      && printf 'one\ntwo-branch\nthree\n' > shared.txt \
      && git add -A && git commit -q -m f1 )
    git clone -q -b main "$ORIGIN" "$UPWC"
    git -C "$UPWC" config user.email up@example.com
    git -C "$UPWC" config user.name Upstream
    C0="$(git -C "$SOURCE_DIR" rev-parse main)"
    devagent_state_set "$STATE" branch "feat/1-x"
    devagent_state_set "$STATE" baseline_sha "$C0"
    printf '# Issue-1 MR\n\nA change.\n\n## Evidence\nsuite: 1/1 bats\n' > "$ISSUE_DIR/mr.md"
    devagent_config_set_bool "$CFG" "project.$TEST_PROJECT.preship.delta" true
}
teardown() { devagent_test_teardown; }

# ---- the fixture -----------------------------------------------------------------

# The stamp a dispatch gets when no tier is configured (rung 1's rc 3 row).
MODEL='agent-default (preship-verifier)'
# The bound report's sections 1 and 2; a leg sets them before _passed. The default
# holds one criterion in the three-line form, whose test file no leg touches
# unless it says so: every delta leg has something to carry.
S1='### AC1. The tool keeps its state
PASS.
tests: tests/keep.bats::keeps its state'
S2='No blocking findings.'

_head() { git -C "$SOURCE_DIR" rev-parse HEAD; }
_sha() { sha256sum < "$1" | cut -c1-64; }

# _report <pinned-head> [model] [tree] [verdict]: write preship.md, five sections.
_report() {
    local st=PASS
    [ "${4:-PASS}" = PASS ] || st=FAIL
    {
        printf 'context: subagent\nmodel: %s\n# Preship verification: Issue-1\n\n' "${2:-$MODEL}"
        printf '## 1. Acceptance criteria executed: %s\n\n%s\n\n' "$st" "$S1"
        printf '## 2. Findings applied and committed: PASS\n\n%s\n\n' "$S2"
        printf '## 3. Push preview: PASS\nClean.\n\n## 4. Evidence cross-check: PASS\nGreen.\n\n'
        printf '## 5. Spec-touch: PASS\nMatches.\n\n'
        printf 'Pinned head: %s\nTree at end: %s\nVerdict: %s\n' "$1" "${3:-clean}" "${4:-PASS}"
    } > "$ISSUE_DIR/preship.md"
}

# _pvh <verb> [args]: the real preship-verified-head.sh, with the issue named.
_pvh() { local verb="$1"; shift; bash "$PVH" "$verb" "$TEST_PROJECT" Issue-1 "$@" >/dev/null; }

# _passed [model] [tree]: a passing preship of HEAD by the real pin, verdict and
# record. Sets VH (the verified head) and REPORT_SHA (the bound report's sha256).
_passed() {
    _pvh pin
    _report "$(_head)" "${1:-$MODEL}" "${2:-clean}"
    _pvh verdict
    _pvh record
    VH="$(_head)"
    REPORT_SHA="$(_sha "$ISSUE_DIR/preship.md")"
}

# _moved [hhmmss]: the next run's steps before the decider, in the command's order
# (commands/preship.md): pin, then supersede. Sets PIN and REPORT_REL, where supersede puts
# the bound report.
_moved() {
    _pvh pin
    PIN="$(_head)"
    DEVAGENT_TIME_OVERRIDE="${1:-101112}" bash "$PF" supersede "$TEST_PROJECT" Issue-1 "$ISSUE_DIR" >/dev/null
    REPORT_REL="analysis/2026-07-09-${1:-101112}-preship-superseded.md"
}

_mode() { run --separate-stderr bash "$PF" mode "$TEST_PROJECT" Issue-1 "$ISSUE_DIR" "$@"; }

# _set <key> <value>: the issue's state key, written as the step scripts write it.
_set() {
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"
        for l in paths io config state active; do . "$DEVAGENT_ROOT/scripts/lib/$l.sh"; done
        state_ctx_set_many "$2" Issue-1 str "$3" "$4"
    ' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$1" "$2"
}

# _fix <path> [content]: one commit on the issue branch that writes <path>.
_fix() {
    ( cd "$SOURCE_DIR" && mkdir -p "$(dirname -- "$1")" && printf '%s\n' "${2:-fix}" > "$1" \
      && git add -- "$1" && git commit -q -m "fix $1" )
}

# _upstream_commit <name>: advance origin's main by one new file; print its SHA.
_upstream_commit() {
    ( cd "$UPWC" && echo "$1" > "$1.txt" && git add "$1.txt" && git commit -q -m "$1" \
      && git push -q origin main && git rev-parse HEAD )
}

# _merge_forward: merge the current origin/main into the issue branch (clean).
_merge_forward() {
    ( cd "$SOURCE_DIR" && git fetch -q origin && git merge -q --no-edit origin/main )
}

# _merge_forward_as_is: merge origin/main and commit whatever git leaves.
_merge_forward_as_is() {
    ( cd "$SOURCE_DIR" && git fetch -q origin \
      && { git merge -q --no-edit origin/main >/dev/null 2>&1 || true; } \
      && git add -A && git commit -q --no-edit )
}

_rebaseline() {
    run "$DEVAGENT_ROOT/scripts/rebaseline.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# _gitwrap <subcommand> <rc>: GITWRAP, a DEVAGENT_GIT that prints nothing and
# exits <rc> for <subcommand>, and is git for every other call.
_gitwrap() {
    GITWRAP="$DEVAGENT_TMP/gitwrap"
    printf '%s\n' '#!/usr/bin/env bash' \
        "for a in \"\$@\"; do [ \"\$a\" != '$1' ] || exit $2; done" \
        'exec git "$@"' > "$GITWRAP"
    chmod +x "$GITWRAP"
}

# ---- what a run left ---------------------------------------------------------------

# _modelog: the messages of the log's `preship: mode ...` entries, in order.
_modelog() {
    grep -E '^- [0-9-]+ [0-9:]+  preship: mode ' "$CL" | sed -E 's/^- [0-9-]+ [0-9:]+  preship: //'
}
# _lastmode: the last mode line's message.
_lastmode() { _modelog | tail -n 1; }

# _full <reason> [n]: the run printed exactly `full <reason>` and exited 0, left
# no .preship-delta, and logged the test's <n>th mode line (default: its first and
# only one), `mode full (<reason>)`.
_full() {
    [ "$status" -eq 0 ] || { printf 'status %s\nstdout: %s\nstderr: %s\n' "$status" "$output" "$stderr"; return 1; }
    [ "$output" = "full $1" ] || { printf 'got:  %s\nwant: full %s\nstderr: %s\n' "$output" "$1" "$stderr"; return 1; }
    [ ! -e "$ISSUE_DIR/.preship-delta" ] || { echo ".preship-delta was left"; return 1; }
    [ "$(_modelog | wc -l)" -eq "${2:-1}" ] || { echo "mode lines:"; _modelog; return 1; }
    [ "$(_lastmode)" = "mode full ($1)" ] || { echo "mode lines:"; _modelog; return 1; }
}

# _delta [n]: the run printed `delta` and the bound report's path and exited 0,
# that path holds the recorded report, .preship-delta exists, and the test's <n>th
# mode line (default: its first and only one) is a `mode delta` one.
_delta() {
    [ "$status" -eq 0 ] || { printf 'status %s\nstdout: %s\nstderr: %s\n' "$status" "$output" "$stderr"; return 1; }
    [ "$output" = "delta"$'\n'"report $REPORT_REL" ] || { printf 'got:\n%s\nstderr: %s\n' "$output" "$stderr"; return 1; }
    [ "$(_sha "$ISSUE_DIR/$REPORT_REL")" = "$REPORT_SHA" ]
    [ -f "$ISSUE_DIR/.preship-delta" ]
    [ "$(_modelog | wc -l)" -eq "${1:-1}" ] || { echo "mode lines:"; _modelog; return 1; }
    [[ "$(_lastmode)" == "mode delta ("* ]] || { echo "mode lines:"; _modelog; return 1; }
}

# _split: read .preship-delta as version 1 says and write its parts to $D.head (the
# six lines after the version line), $D.carry (the K carry lines), $D.changes (the
# N paths, NUL-ended) and $D.idir (the M issue-directory paths, NUL-ended). Fails
# on any other shape: a count that does not match, bytes after the last list.
_split() {
    python3 - "$ISSUE_DIR/.preship-delta" "$D" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
out = sys.argv[2]
head = data.split(b"\n", 7)
assert len(head) == 8, "fewer than seven lines"
assert head[0] == b"preship-delta 1", head[0]
pairs = [line.split(b" ", 1) for line in head[1:7]]
assert [p[0] for p in pairs] == [b"from", b"pin", b"base", b"report", b"carry", b"paths"], pairs
k, n = int(pairs[4][1]), int(pairs[5][1])
rest = head[7].split(b"\n", k)
assert len(rest) == k + 1, "fewer than K carry lines"
carry, tail = rest[:k], rest[k]
fields = tail.split(b"\0")
assert fields[-1] == b"", "the last list is not NUL-ended"
fields.pop()
assert len(fields) > n and fields[n].startswith(b"idir "), "no idir line after N paths"
m = int(fields[n][5:])
assert len(fields) == n + 1 + m, "M does not match the paths after the idir line"
open(out + ".head", "wb").write(b"".join(line + b"\n" for line in head[1:7]))
open(out + ".carry", "wb").write(b"".join(line + b"\n" for line in carry))
open(out + ".changes", "wb").write(b"".join(p + b"\0" for p in fields[:n]))
open(out + ".idir", "wb").write(b"".join(p + b"\0" for p in fields[n + 1:]))
PY
}
# _hdr <key>: a header value of the file _split read.
_hdr() { sed -n "s/^$1 //p" "$D.head"; }
