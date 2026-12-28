#!/usr/bin/env bats
# #885 Task 7: scripts/preship-verified-head.sh. `pin` persists the HEAD the
# preship verifier is about to read (preship_pin_head) and prints it; `record`
# reads the pin back after the verifier's turn (no shell variable crosses that
# turn, register Issue-578), refuses when HEAD moved, else writes verified_head
# and clears the pin. A post-ship pass also clears a mergemr stop that a fresh
# preship remedies (rules 10, 11, 14, 15, or a failed post-ship preship) — and
# no other [!]. Real throwaway git repo: the test project's SOURCE_DIR.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (#1240 legs)
load 'helpers/common'
bats_require_minimum_version 1.5.0

setup() {
    devagent_test_setup
    export STATE="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    export ISSUE_DIR="$DEVDOC_DIR/Issue-1"
    export CL="$ISSUE_DIR/checklist.md"
    export PVH="$DEVAGENT_ROOT/scripts/preship-verified-head.sh"
    ( cd "$SOURCE_DIR" \
      && git checkout -q -b feat/1-x \
      && echo f1 > f1.txt && git add f1.txt && git commit -q -m f1 )
    devagent_state_set "$STATE" branch "feat/1-x"
    devagent_state_set "$STATE" baseline_sha "$(git -C "$SOURCE_DIR" rev-parse main)"
}
teardown() { devagent_test_teardown; }

# _key <key>: the issue's state value as the step scripts read it.
_key() {
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"
        . "$DEVAGENT_ROOT/scripts/lib/paths.sh"
        . "$DEVAGENT_ROOT/scripts/lib/io.sh"
        . "$DEVAGENT_ROOT/scripts/lib/config.sh"
        . "$DEVAGENT_ROOT/scripts/lib/state.sh"
        . "$DEVAGENT_ROOT/scripts/lib/active.sh"
        state_ctx_get "$2" "$3" Issue-1 || exit   # as the scripts guard it: a bare call dies on a table miss
    ' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$1"
}

_head() { git -C "$SOURCE_DIR" rev-parse HEAD; }
_rows() { grep -E '^- \[.\] +[0-9]+\. ' "$CL"; }

# _postship_checklist: a shipped issue whose mergemr row is pending.
_postship_checklist() {
    cat > "$CL" <<'EOF'
# Issue-1 — Workflow checklist

Template: standard
Created: 2026-05-19 14:00
Active revision: 1

## Revision 1

- [x]  0. pull
- [x]  2. draft
- [x]  9. implement
- [x] 12. commit
- [x] 16. redmr
- [x] 17. preship
- [x] 18. ship
- [x] 19. mergetoall
- [ ] 20. mergemr
- [ ] 21. updatewbs
- [ ] 22. impact
- [ ] 23. lessonslearned
- [ ] 24. cleanup

## Log
- 2026-05-19 14:00  pull: fixture seed
EOF
}

# _stop <step-name> <reason>: the [!] + STUCK pair exactly as checklist-stuck.sh
# writes it (Task 9's mergemr writes `mergemr rule <N>: <text>` this way).
_stop() {
    run "$DEVAGENT_ROOT/scripts/checklist-stuck.sh" --name "$1" "$ISSUE_DIR" "$2"
    [ "$status" -eq 0 ]
    [ -f "$ISSUE_DIR/STUCK" ]
}

# _pin_record: one passing preship's two calls around the report the session writes,
# plain `bash <script> <verb> <project>`.
_pin_record() {
    run bash "$PVH" pin "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 0 ]
    _pass_report
    run bash "$PVH" record "$TEST_PROJECT"
    echo "$output" >&2
}

@test "#885 preship-verified-head: pin prints HEAD and persists preship_pin_head" {
    local h; h="$(_head)"
    run bash "$PVH" pin "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 0 ]
    [ "$output" = "$h" ]
    [[ "$output" =~ ^[0-9a-f]{40}$ ]]
    [ "$(_key preship_pin_head)" = "$h" ]
    [ -z "$(_key verified_head)" ]
}

@test "#885 preship-verified-head: record writes verified_head, clears the pin, logs it" {
    local h; h="$(_head)"
    _pin_record
    [ "$status" -eq 0 ]
    [[ "$output" == *"preship-verified-head: verified_head $h"* ]]
    [ "$(_key verified_head)" = "$h" ]
    [ -z "$(_key preship_pin_head)" ]
    grep -qE "^- [0-9-]+ [0-9:]+  preship: verified_head $h$" "$CL"
}

@test "#1125 preship-verified-head: record writes verified_by = preship" {
    _pin_record
    [ "$status" -eq 0 ]
    [ "$(_key verified_by)" = preship ]
}

@test "#1125 preship-verified-head: record writes verified_by = preship over a prior forward" {
    devagent_state_set "$STATE" verified_by forward
    _pin_record
    [ "$status" -eq 0 ]
    [ "$(_key verified_by)" = preship ]
}

@test "#885 preship-verified-head: record without a pin refuses" {
    run bash "$PVH" record "$TEST_PROJECT" Issue-1
    echo "$output" >&2
    [ "$status" -eq 1 ]
    [[ "$output" == *"preship-verified-head: no pin recorded; run pin first"* ]]
    [ -z "$(_key verified_head)" ]
}

@test "#885 preship-verified-head: a commit between pin and record leaves verified_head unwritten" {
    local h1 h2
    h1="$(_head)"
    run bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    ( cd "$SOURCE_DIR" && echo f2 > f2.txt && git add f2.txt && git commit -q -m f2 )
    h2="$(_head)"
    run bash "$PVH" record "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 1 ]
    [[ "$output" == *"preship-verified-head: HEAD moved during preship (${h1:0:7} → ${h2:0:7}); nothing recorded"* ]]
    [ -z "$(_key verified_head)" ]
    run grep -q 'preship: verified_head' "$CL"
    [ "$status" -eq 1 ]
}

@test "#885 preship-verified-head: record refuses off-branch" {
    local h; h="$(_head)"
    run bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    git -C "$SOURCE_DIR" checkout -q main
    run bash "$PVH" record "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 1 ]
    [[ "$output" == *"preship-verified-head: HEAD is on main, not the issue branch feat/1-x"* ]]
    [ -z "$(_key verified_head)" ]
    # pin refuses the same way and writes nothing: the earlier pin (the issue
    # branch's head) survives, main's head is not pinned over it.
    run bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"preship-verified-head: HEAD is on main, not the issue branch feat/1-x"* ]]
    [ "$(_key preship_pin_head)" = "$h" ]
}

# _clears <reason> [<form>]: a post-ship pass clears the mergemr stop carrying
# <reason>; with <form>, its STUCK is first rewritten in that pre-#909 form
# (tests/lib/stuck-forms.bash).
_clears() {
    local reason="$1" form="${2:-}" h
    _postship_checklist
    _stop mergemr "$reason"
    [ -z "$form" ] || stuck_old_form "$form" "$ISSUE_DIR/STUCK" 20 mergemr "$reason" 19 mergetoall
    h="$(_head)"
    _pin_record
    [ "$status" -eq 0 ]
    [ "$(_key verified_head)" = "$h" ]
    assert_step "$CL" 20 ' ' mergemr
    [ ! -f "$ISSUE_DIR/STUCK" ]
    grep -qE "^- [0-9-]+ [0-9:]+  preship: verified_head $h$" "$CL"
    grep -qF "  preship: cleared mergemr stop (${reason:0:60})" "$CL"
    [[ "$output" == *"preship: cleared mergemr stop (${reason:0:60})"* ]]
}

@test "#885 preship-verified-head: post-ship pass clears a rule 11 stop" {
    _clears "mergemr rule 11: PR head abc1234 was not verified; run /devagent:preship on it (auto-merge disabled)"
}

@test "#885 preship-verified-head: post-ship pass clears a rule 10 stop" {
    _clears "mergemr rule 10: no verified head for this PR; run /devagent:preship"
}

@test "#885 preship-verified-head: post-ship pass clears a rule 14 stop" {
    _clears "mergemr rule 14: conflict with main; merge it forward, run rebaseline.sh, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
}

@test "#885 preship-verified-head: post-ship pass clears a rule 15 stop" {
    _clears "mergemr rule 15: ci: red (1 failed: test); fix it, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
}

@test "#885 preship-verified-head: post-ship pass clears a failed post-ship preship stop" {
    _clears "preship: AC 3 not met"
}

@test "#1125 preship-verified-head: record clears a new-format rule-14 stop" {
    _clears "mergemr rule 14: conflict only in CHANGELOG.md; merge it forward keeping both sides' lines, run rebaseline.sh, push, then run preship-verified-head.sh forward"
}

@test "#1125 preship-verified-head: record clears the forward rule-17 stop" {
    _clears "mergemr rule 17: head abc1234 was recorded by forward and merges only on green CI (none); to verify it in full, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
}

@test "#1125 preship-verified-head: record leaves a rule-17 stop that is not forward's" {
    local h
    _postship_checklist
    _stop mergemr "mergemr rule 17: merge failed; gh exited 1"
    cp "$ISSUE_DIR/STUCK" "$DEVAGENT_TMP/STUCK.before"
    _pin_record
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '!' mergemr
    cmp -s "$ISSUE_DIR/STUCK" "$DEVAGENT_TMP/STUCK.before"
}

@test "#885 preship-verified-head: a rule 9 stop is not cleared" {
    local h
    _postship_checklist
    _stop mergemr "mergemr rule 9: PR is not on acme/testproj; it is on me/testproj. Fix mr_url or code_source, then run /devagent:unstuck"
    cp "$ISSUE_DIR/STUCK" "$DEVAGENT_TMP/STUCK.before"
    h="$(_head)"
    _pin_record
    [ "$status" -eq 0 ]
    [ "$(_key verified_head)" = "$h" ]
    assert_step "$CL" 20 '!' mergemr
    cmp -s "$ISSUE_DIR/STUCK" "$DEVAGENT_TMP/STUCK.before"
    run grep -q 'cleared mergemr stop' "$CL"
    [ "$status" -eq 1 ]
}

@test "#885 preship-verified-head: a mergetoall [!] is not cleared" {
    local h
    _postship_checklist
    mark_step "$CL" 19 ' '
    _stop mergetoall "preship: AC 3 not met"
    cp "$ISSUE_DIR/STUCK" "$DEVAGENT_TMP/STUCK.before"
    h="$(_head)"
    _pin_record
    [ "$status" -eq 0 ]
    [ "$(_key verified_head)" = "$h" ]
    assert_step "$CL" 19 '!' mergetoall
    assert_step "$CL" 20 ' ' mergemr
    cmp -s "$ISSUE_DIR/STUCK" "$DEVAGENT_TMP/STUCK.before"
    run grep -q 'cleared mergemr stop' "$CL"
    [ "$status" -eq 1 ]
}

@test "#885 preship-verified-head: pre-ship record touches no row" {
    _rows > "$DEVAGENT_TMP/rows.before"
    _pin_record
    [ "$status" -eq 0 ]
    _rows | cmp -s - "$DEVAGENT_TMP/rows.before"
    [ ! -f "$ISSUE_DIR/STUCK" ]
}

@test "#885 preship-verified-head: a mergemr stop is not cleared while ship is not [x]" {
    _postship_checklist
    mark_step "$CL" 18 ' '
    _stop mergemr "mergemr rule 11: PR head abc1234 was not verified; run /devagent:preship on it"
    _pin_record
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '!' mergemr
    [ -f "$ISSUE_DIR/STUCK" ]
    run grep -q 'cleared mergemr stop' "$CL"
    [ "$status" -eq 1 ]
}

@test "#909 preship-verified-head: record clears a mergemr stop written in stuck.sh's old forms" {
    . "$DEVAGENT_ROOT/tests/lib/stuck-forms.bash"
    local f
    for f in sh sh-nolg; do
        _clears "mergemr rule 10: no verified head for this PR; run /devagent:preship" "$f"
    done
}

# ---- #1240: the pin keys, the verdict record --------------------------------

# _digest: the input digest now, computed by the lib with the step scripts' libs.
_digest() {
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"
        for l in paths io config state active ci preship-report; do . "$DEVAGENT_ROOT/scripts/lib/$l.sh"; done
        preship_inputs_digest "$2" "$3" "$DEVAGENT_ROOT"
    ' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$ISSUE_DIR"
}
# _req_checks <toml value>: set required_checks right after the project header.
_req_checks() {
    local cfg="$HOME/.claude/devagent/config.toml" line out=""
    while IFS= read -r line; do
        out+="$line"$'\n'
        [ "$line" != "[project.$TEST_PROJECT]" ] || out+="required_checks = $1"$'\n'
    done < "$cfg"
    printf '%s' "$out" > "$cfg"
}

@test "#1240 pin stores tree, baseline and inputs beside the head; stdout is only the SHA" {
    printf 'issue\n' > "$ISSUE_DIR/issue.md"
    local h; h="$(_head)"
    run --separate-stderr bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [ "$output" = "$h" ]
    [ "$(_key preship_pin_head)" = "$h" ]
    [ "$(_key preship_pin_tree)" = clean ]
    [ "$(_key preship_pin_baseline)" = "$(git -C "$SOURCE_DIR" rev-parse main)" ]
    local want; want="$(_digest)"
    [[ "$want" =~ ^[0-9a-f]{64}$ ]]
    [ "$(_key preship_pin_inputs)" = "$want" ]
}

@test "#1240 pin with a modified tracked file stores preship_pin_tree dirty" {
    echo changed >> "$SOURCE_DIR/f1.txt"
    run --separate-stderr bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [ "$(_key preship_pin_tree)" = dirty ]
}

@test "#1240 pin with an uncomputable digest stores empty inputs, warns, and exits 0" {
    devagent_state_set "$STATE" preship_pin_inputs "stale"
    _req_checks '"not a list"'
    local h; h="$(_head)"
    run --separate-stderr bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [ "$output" = "$h" ]
    [[ "$stderr" == *"preship-verified-head: could not compute the input digest ("*"); this run's verdict will be unknown"* ]]
    [ -z "$(_key preship_pin_inputs)" ]
    [ "$(_key preship_pin_head)" = "$h" ]
}

# _report <pinned-head> [tree] [verdict] [model]: write preship.md, five PASS sections.
_report() {
    {
        printf 'context: subagent\nmodel: %s\n# Preship verification: Issue-1\n\n' "${4:-opus}"
        local n
        for n in 1 2 3 4 5; do printf '## %s. Verification %s: PASS\nBody.\n\n' "$n" "$n"; done
        printf 'Pinned head: %s\nTree at end: %s\nVerdict: %s\n' "$1" "${2:-clean}" "${3:-PASS}"
    } > "$ISSUE_DIR/preship.md"
}
_sha() { sha256sum < "$1" | cut -c1-64; }
_show() { run --separate-stderr bash "$PVH" verdict-show "$TEST_PROJECT"; }
_verdict() { run --separate-stderr bash "$PVH" verdict "$TEST_PROJECT" "$@"; }
# _logged <text>: the checklist log holds `preship: <text>` as a whole entry.
_logged() {
    grep -qF -- "  preship: $1" "$CL" && [ "$(grep -F -- "  preship: $1" "$CL" | sed 's/.*  preship: //' | tail -n 1)" = "$1" ] \
        || { echo "log lacks: preship: $1"; grep 'preship:' "$CL"; return 1; }
}
# _lines8 <verdict> <head> <failed> <report> <model> <baseline> <tree> <inputs>
_lines8() { printf 'verdict %s\nhead %s\nfailed %s\nreport %s\nmodel %s\nbaseline %s\ntree %s\ninputs %s\n' "$@"; }
_eq() { [ "$output" = "$1" ] || { printf 'got:\n%s\nwant:\n%s\nstderr: %s\n' "$output" "$1" "${stderr:-}"; return 1; }; }

@test "#1240 verdict after pin records the report and verdict-show prints the expected eight lines" {
    printf 'issue\n' > "$ISSUE_DIR/issue.md"
    local h; h="$(_head)"
    run --separate-stderr bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    _report "$h"
    _verdict
    [ "$status" -eq 0 ]
    _eq "verdict pass $h"
    _logged "verdict pass $h"
    _show
    [ "$status" -eq 0 ]
    _eq "$(_lines8 pass "$h" - "$(_sha "$ISSUE_DIR/preship.md")" opus "$(git -C "$SOURCE_DIR" rev-parse main)" clean match)"
}

@test "#1240 verdict records unknown when Pinned head is not the pin" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    _report ffffffffffffffffffffffffffffffffffffffff
    _verdict
    [ "$status" -eq 0 ]
    _eq "verdict unknown $h (Pinned head is not the pin)"
    _logged "verdict unknown $h (Pinned head is not the pin)"
    _show
    [ "${lines[0]}" = "verdict unknown" ]
}

@test "#1240 verdict records unknown when HEAD moved off the pin" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    _report "$h"
    git -C "$SOURCE_DIR" commit -q --allow-empty -m moved
    _verdict
    [ "$status" -eq 0 ]
    _eq "verdict unknown $h (HEAD is not the pin)"
    _logged "verdict unknown $h (HEAD is not the pin)"
}

@test "#1240 verdict records unknown when issue.md changed after pin" {
    printf 'issue\n' > "$ISSUE_DIR/issue.md"
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    _report "$h"
    printf 'issue edited\n' > "$ISSUE_DIR/issue.md"
    _verdict
    [ "$status" -eq 0 ]
    _eq "verdict unknown $h (inputs changed since pin)"
    _logged "verdict unknown $h (inputs changed since pin)"
}

@test "#1240 verdict records unknown when the report does not parse" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    _report "$h" clean FAIL      # FAIL with no FAIL section
    _verdict
    [ "$status" -eq 0 ]
    _eq "verdict unknown $h (verdict contradicts statuses)"
    _logged "verdict unknown $h (verdict contradicts statuses)"
}

@test "#1240 verdict with no pin records unknown and logs - for the head" {
    _report "$(_head)"
    _verdict
    [ "$status" -eq 0 ]
    _eq "verdict unknown - (no pin)"
    _logged "verdict unknown - (no pin)"
}

@test "#1240 verdict --unknown records unknown with the pin" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    [ ! -e "$ISSUE_DIR/preship.md" ]
    _verdict --unknown
    [ "$status" -eq 0 ]
    _eq "verdict unknown $h (lint rejected the report twice)"
    _logged "verdict unknown $h (lint rejected the report twice)"
    _show
    [ "$status" -eq 0 ]
    _eq "$(_lines8 unknown "$h" - - - "$(git -C "$SOURCE_DIR" rev-parse main)" - match)"
    # the flag may come before the issue too
    run --separate-stderr bash "$PVH" verdict "$TEST_PROJECT" --unknown Issue-1
    [ "$status" -eq 0 ]
}

@test "#1240 verdict-show prints inputs changed after a redmr-r2 artifact or an evidence file is added" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    _report "$h"
    _verdict
    [ "$status" -eq 0 ]
    _show; [ "${lines[7]}" = "inputs match" ]
    printf 'r2\n' > "$ISSUE_DIR/analysis/2026-12-01-redmr-r2.md"
    _show; [ "$status" -eq 0 ]; [ "${lines[7]}" = "inputs changed" ]
    rm "$ISSUE_DIR/analysis/2026-12-01-redmr-r2.md"
    _show; [ "${lines[7]}" = "inputs match" ]
    mkdir -p "$ISSUE_DIR/evidence"; printf 'a\n' > "$ISSUE_DIR/evidence/a.txt"
    _show; [ "$status" -eq 0 ]; [ "${lines[7]}" = "inputs changed" ]
}

@test "#1240 verdict-show compares the verdict's digest, not a newer pin's" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    _report "$h"
    _verdict; [ "$status" -eq 0 ]
    run bash "$PVH" record "$TEST_PROJECT"; [ "$status" -eq 0 ]
    ( cd "$SOURCE_DIR" && echo f2 > f2.txt && git add f2.txt && git commit -q -m f2 )
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    _show; [ "$status" -eq 0 ]; [ "${lines[1]}" = "head $h" ]; [ "${lines[7]}" = "inputs match" ]
    printf 'r2\n' > "$ISSUE_DIR/analysis/2026-12-01-redmr-r2.md"
    _show; [ "${lines[7]}" = "inputs changed" ]
    # Discriminating leg: an input added BEFORE a newer pin still reads changed,
    # because the newer pin's digest already holds it and the verdict's does not.
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    _show; [ "${lines[7]}" = "inputs changed" ]
}

@test "#1240 tree dirty when the tree was dirty at pin, the report says dirty, or the tree is dirty only at verdict" {
    local h; h="$(_head)"
    # control: clean at pin, in the report, and at verdict
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null; _report "$h"; _verdict
    _show; [ "${lines[6]}" = "tree clean" ]
    # dirty at pin only
    echo dirt >> "$SOURCE_DIR/f1.txt"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    git -C "$SOURCE_DIR" checkout -q -- f1.txt
    _report "$h"; _verdict
    _show; [ "${lines[6]}" = "tree dirty" ]
    # the report says dirty, both trees clean
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null; _report "$h" dirty; _verdict
    _show; [ "${lines[6]}" = "tree dirty" ]
    # dirty only at verdict
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null; _report "$h"
    echo dirt >> "$SOURCE_DIR/f1.txt"
    _verdict
    _show; [ "${lines[6]}" = "tree dirty" ]
}

@test "#1240 a verdict that fails after its first write leaves verdict unknown with the new head" {
    local a b
    a="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null; _report "$a"; _verdict
    _show; [ "${lines[0]}" = "verdict pass" ]; [ "${lines[1]}" = "head $a" ]
    ( cd "$SOURCE_DIR" && echo f2 > f2.txt && git add f2.txt && git commit -q -m f2 )
    b="$(_head)"
    [ "$a" != "$b" ]
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    rm "$ISSUE_DIR/preship.md"
    _verdict
    [ "$status" -eq 1 ]
    _show
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "verdict unknown" ]
    [ "${lines[1]}" = "head $b" ]
    [ "${lines[2]}" = "failed -" ]
    [ "${lines[3]}" = "report -" ]
    [ "${lines[4]}" = "model -" ]
    [ "${lines[6]}" = "tree -" ]
}

@test "#1240 usage: an unknown flag, or --unknown with another verb, exits 2" {
    local u='usage: preship-verified-head.sh (pin|record|forward|verdict|verdict-show) <project> [issue]; verdict also takes --unknown'
    run --separate-stderr bash "$PVH" verdict "$TEST_PROJECT" --bogus
    [ "$status" -eq 2 ]; [ "$stderr" = "$u" ]
    run --separate-stderr bash "$PVH" pin "$TEST_PROJECT" --unknown
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$PVH" verdict-show "$TEST_PROJECT" --unknown
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$PVH" verdict "$TEST_PROJECT" Issue-1 Issue-2
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$PVH" bogus "$TEST_PROJECT"
    [ "$status" -eq 2 ]; [ "$stderr" = "$u" ]
}

@test "#1240 verdict-show with no record prints verdict none and - for every value; an unparseable state exits 1" {
    _show
    [ "$status" -eq 0 ]
    _eq "$(_lines8 none - - - - - - -)"
    printf 'this is = = not toml [[[\n' >> "$STATE"
    _show
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "#1240 prior kept: after run 2's supersede and write, run 1's report is in analysis/ and matches its recorded hash" {
    local h saved
    h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null; _report "$h"; _verdict
    [ "$status" -eq 0 ]
    _show; saved="${lines[3]#report }"
    [[ "$saved" =~ ^[0-9a-f]{64}$ ]]
    run --separate-stderr bash "$DEVAGENT_ROOT/scripts/preship-preflight.sh" supersede "$TEST_PROJECT" Issue-1 "$ISSUE_DIR"
    [ "$status" -eq 0 ]
    _report "$h" clean PASS fable                    # run 2's different report
    [ "$(_sha "$ISSUE_DIR/preship.md")" != "$saved" ]
    run bash -c '. "$1/scripts/lib/preship-report.sh" && preship_report_locate "$2" "$3"' _ "$DEVAGENT_ROOT" "$ISSUE_DIR" "$saved"
    [ "$status" -eq 0 ]
    [[ "$output" =~ ^analysis/[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}-preship-superseded\.md$ ]]
    [ "$(_sha "$ISSUE_DIR/$output")" = "$saved" ]
}

# _st <fn> [args...]: a state.sh function, with the step scripts' libs sourced.
_st() {
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"; shift
        for l in paths io config state active; do . "$DEVAGENT_ROOT/scripts/lib/$l.sh"; done
        "$@"
    ' _ "$DEVAGENT_ROOT" "$@"
}
# _issue2: Issue-2's issue dir, on the same branch so the prelude passes.
_issue2() {
    mkdir -p "$DEVDOC_DIR/Issue-2"
    cp "$CL" "$DEVDOC_DIR/Issue-2/checklist.md"
}

@test "#1240 after revise.sh, verdict-show prints verdict none and - for every value" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null; _report "$h"; _verdict
    _show; [ "${lines[0]}" = "verdict pass" ]
    mkdir -p "$ISSUE_DIR/revisions/r1"
    printf '# Comments\n\n### @reviewer\nfix it\n' > "$ISSUE_DIR/revisions/r1/comments.md"
    run env -u DEVAGENT_CHAIN_CMD bash "$DEVAGENT_ROOT/scripts/revise.sh" "$TEST_PROJECT" Issue-1 --no-chain
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    _show
    [ "$status" -eq 0 ]
    _eq "$(_lines8 none - - - - - - -)"
}

@test "#1240 cleanup then pulling another issue leaves that issue verdict none" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null; _report "$h"; _verdict
    _show; [ "${lines[0]}" = "verdict pass" ]
    _issue2
    _st state_cleanup_finish "$TEST_PROJECT"
    _st state_pull_promote "$TEST_PROJECT" Issue-2 "$DEVDOC_DIR/Issue-2"
    _st state_ctx_set_many "$TEST_PROJECT" Issue-2 str branch feat/1-x
    run --separate-stderr bash "$PVH" verdict-show "$TEST_PROJECT" Issue-2
    [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
    _eq "$(_lines8 none - - - - - - -)"
}

@test "#1240 park then resume keeps the record" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null; _report "$h"; _verdict
    _show; local before=$output
    [ "${lines[0]}" = "verdict pass" ]
    _issue2
    # Displace Issue-1 by pulling Issue-2 (snapshots Issue-1), give Issue-2 its own
    # record, then resume Issue-1: its record comes back, not Issue-2's.
    _st state_pull_promote "$TEST_PROJECT" Issue-2 "$DEVDOC_DIR/Issue-2" Issue-1
    _st state_ctx_set_many "$TEST_PROJECT" Issue-2 str branch feat/1-x str preship_verdict fail \
        str preship_verdict_head ffffffffffffffffffffffffffffffffffffffff
    _st state_context_save "$TEST_PROJECT" Issue-2
    _st state_resume_promote_restore "$TEST_PROJECT" Issue-1 "$ISSUE_DIR"
    _show
    [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
    _eq "$before"
}

@test "#1240 verdict-show exits non-zero with nothing on stdout when one key's read fails" {
    local h; h="$(_head)"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null; _report "$h"; _verdict
    _show; [ "${lines[1]}" = "head $h" ]
    # python3 shim: the state read of preship_verdict_head alone fails as an
    # unparseable file does (exit 2); every other call runs the real python3.
    local shim="$BATS_TEST_TMPDIR/pyshim" real; real="$(command -v python3)"
    mkdir -p "$shim"
    printf '#!/usr/bin/env bash\ncase " $* " in *" get "*"context.Issue-1.preship_verdict_head "*) exit 2 ;; esac\nexec %q "$@"\n' "$real" > "$shim/python3"
    chmod +x "$shim/python3"
    run --separate-stderr env PATH="$shim:$PATH" bash "$PVH" verdict-show "$TEST_PROJECT"
    [ "$status" -ne 0 ] || { echo "stdout: $output"; return 1; }
    [ -z "$output" ]
}

# ---- #1062: pin fingerprints the preship.md it finds -------------------------------

@test "#1062 pin stores none when there is no preship.md, and its sha256 when there is one" {
    local h; h="$(_head)"
    run --separate-stderr bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]; [ "$output" = "$h" ]
    [ "$(_key preship_pin_report)" = none ]
    _report "$h"
    run --separate-stderr bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]; [ "$output" = "$h" ]
    [ "$(_key preship_pin_report)" = "$(_sha "$ISSUE_DIR/preship.md")" ]
}

@test "#1062 pin refuses when preship.md cannot be hashed and keeps the earlier pin" {
    local h; h="$(_head)"
    _report "$h"
    bash "$PVH" pin "$TEST_PROJECT" >/dev/null
    local was; was="$(_sha "$ISSUE_DIR/preship.md")"
    rm "$ISSUE_DIR/preship.md"; ln -s nowhere "$ISSUE_DIR/preship.md"   # a dangling link fails for root too
    git -C "$SOURCE_DIR" commit -q --allow-empty -m moved
    run --separate-stderr bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 1 ]; [ -z "$output" ]
    [[ "$stderr" == *": preship-verified-head: cannot hash $ISSUE_DIR/preship.md; nothing pinned" ]] && [[ "$stderr" != *$'\n'* ]] || { echo "$stderr"; return 1; }
    [ "$(_key preship_pin_head)" = "$h" ]
    [ "$(_key preship_pin_report)" = "$was" ]
}

# ---- #1062: record needs this run's passing preship.md -----------------------------

_pin() { bash "$PVH" pin "$TEST_PROJECT" >/dev/null; }
_record() { run --separate-stderr bash "$PVH" record "$TEST_PROJECT"; }
# _refused <text>: the last _record refused with one stderr line that holds <text> and
# names preship.md, is safe inside a double-quoted argument, and wrote nothing.
_refused() {
    [ "$status" -eq 1 ] || { echo "status $status: $output $stderr"; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == *"$1"* && "$stderr" == *preship.md* && "$stderr" == *"; nothing recorded"* ]] || { echo "stderr: $stderr"; return 1; }
    [[ "$stderr" != *[$'\n`$"\'']* ]] || { echo "unsafe or more than one line: $stderr"; return 1; }
    [ -z "$(_key verified_head)" ]
    [ "$(_key preship_pin_head)" = "$(_head)" ]
    ! grep -q 'preship: verified_head' "$CL" || return 1
}
_recorded() {
    [ "$status" -eq 0 ] || { echo "status $status: $stderr"; return 1; }
    [ "$(_key verified_head)" = "$(_head)" ]
    [ -z "$(_key preship_pin_head)" ]
    [ "$(_key verified_by)" = preship ]
}

@test "#1062 record refuses without a passing preship.md" {
    _pin; _record
    _refused "no preship.md in $ISSUE_DIR"
}

@test "#1062 record refuses a FAIL verdict" {
    _pin; _pass_report "Verdict: FAIL"; _record
    _refused "preship.md does not end with a PASS verdict"
}

@test "#1062 record refuses any other verdict" {
    local v
    _pin
    for v in "Verdict: SHIP" "no verdict line" $'Verdict: FAIL\n```\nVerdict: PASS\n```' \
        $'```\nVerdict: PASS\n```\ncut off mid-sen' $'Verdict: PASS\nVERDICT: FAIL'; do
        _pass_report "$v"; _record
        _refused "preship.md does not end with a PASS verdict" || { echo "verdict: $v"; return 1; }
    done
}

@test "#1062 record names a code fence as a possible cause" {
    # Each has a line that reads Verdict: PASS, so the message must not only say it does not end with one.
    local v
    _pin
    for v in $'```\nVerdict: FAIL\n```\nVerdict: PASS' $'```\nan unclosed fence\nVerdict: PASS' \
        $'Verdict: PASS\n```\na stray opener'; do
        _pass_report "$v"; _record
        _refused "or a code fence is unclosed, hides it or quotes a FAIL verdict" || { echo "verdict: $v"; return 1; }
    done
}

@test "#1062 record refuses a preship.md older than the pin" {
    _pass_report; _pin; _record
    _refused "preship.md is unchanged since pin ran"
    touch "$ISSUE_DIR/preship.md"; _record        # the bytes count, not the time
    _refused "preship.md is unchanged since pin ran"
    # The message says to run preship again: that records.
    _pin; _pass_report; _record
    _recorded
}

@test "#1062 record refuses an archived report copied back" {
    _pass_report; _pin
    bash "$DEVAGENT_ROOT/scripts/preship-preflight.sh" supersede "$TEST_PROJECT" Issue-1 "$ISSUE_DIR"
    _record; _refused "no preship.md in $ISSUE_DIR"
    cp "$ISSUE_DIR"/analysis/*-preship-superseded.md "$ISSUE_DIR/preship.md"
    _record; _refused "preship.md is unchanged since pin ran"
}

@test "#1062 record refuses a pin that carries no report fingerprint" {
    # The key in neither home, as a pin by an older devagent leaves it.
    devagent_state_set "$STATE" preship_pin_head "$(_head)"
    ! grep -q preship_pin_report "$STATE" || return 1
    _pass_report; _record
    _refused "written by an older devagent"
    # The message says to run preship again: that records.
    _pin; _pass_report; _record
    _recorded
}

@test "#1062 record refuses a pin whose report fingerprint is empty" {
    _pin; _pass_report
    _st state_ctx_set_many "$TEST_PROJECT" Issue-1 str preship_pin_report ""
    _record; _refused "written by an older devagent"
}

# _broken <tool>: a PATH dir whose <tool> exits 1 with a message on stderr.
_broken() {
    local d="$BATS_TEST_TMPDIR/broken-$1"
    mkdir -p "$d"
    printf '#!/usr/bin/env bash\necho "%s: broken" >&2\nexit 1\n' "$1" > "$d/$1"
    chmod +x "$d/$1"
    printf '%s' "$d"
}

@test "#1062 record refuses when preship.md cannot be hashed" {
    _pass_report; _pin                             # unchanged, so a swallowed failure would record it
    run --separate-stderr env PATH="$(_broken sha256sum):$PATH" bash "$PVH" record "$TEST_PROJECT"
    _refused "cannot hash $ISSUE_DIR/preship.md"
}

@test "#1062 record refuses when preship.md cannot be parsed" {
    _pin; _pass_report
    # An awk that fails only on the report parser; every other call runs the real one.
    local d real; d="$(_broken awk)"; real="$(command -v awk)"
    printf '#!/usr/bin/env bash\ncase "${*: -1}" in */preship.md) echo "awk: broken" >&2; exit 1 ;; esac\nexec %q "$@"\n' "$real" > "$d/awk"
    run --separate-stderr env PATH="$d:$PATH" bash "$PVH" record "$TEST_PROJECT"
    _refused "could not parse $ISSUE_DIR/preship.md"
}

@test "#1062 record accepts Verdict: PASS" {
    _pin; _pass_report "Verdict: PASS"; _record
    _recorded
}

# _parked_and_back: Issue-1 is parked, Issue-2 passes its own preship and is cleaned up,
# and Issue-1 is resumed (#1363).
_parked_and_back() {
    run "$DEVAGENT_ROOT/scripts/park.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"
        for l in paths io config state; do . "$DEVAGENT_ROOT/scripts/lib/$l.sh"; done
        state_pull_promote "$2" Issue-2 "$3/Issue-2"
        state_issue_set_many "$2" Issue-2 str verified_head "$4" str preship_pin_head "" str verified_by preship
        state_issue_forget "$2" Issue-2
        state_cleanup_finish "$2"
    ' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$DEVDOC_DIR" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
    run "$DEVAGENT_ROOT/scripts/resume.sh" "$TEST_PROJECT" Issue-1
    echo "$output" >&2
    [ "$status" -eq 0 ]
}

@test "#1363 a pin survives a park: record succeeds when HEAD has not moved" {
    run bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    _parked_and_back
    _pass_report
    run bash "$PVH" record "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 0 ]
    [ "$(_key verified_head)" = "$(_head)" ]
    [ "$(_key verified_by)" = preship ]
}

@test "#1363 a pin survives a park: record refuses a moved HEAD" {
    run bash "$PVH" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    _parked_and_back
    ( cd "$SOURCE_DIR" && echo f2 > f2.txt && git add f2.txt && git commit -q -m f2 )
    _pass_report
    run bash "$PVH" record "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 1 ]
    [[ "$output" == *"HEAD moved during preship"* ]]
    [ -z "$(_key verified_head)" ]
}

@test "#1062 record accepts Verdict: PASS with a dash explanation" {
    _pin; _pass_report "Verdict: PASS — all five verifications pass"; _record
    _recorded
}

@test "#1062 record accepts Verdict: PASS with a parenthesis" {
    _pin; _pass_report "Verdict: PASS (gate open)"; _record
    _recorded
}

@test "#1062 record goes on when verdict recorded unknown" {
    _pin; _pass_report; _verdict
    [[ "$output" == "verdict unknown "* ]]
    _record
    _recorded
}

@test "#1062 a refused record leaves the mergemr stop and STUCK" {
    _postship_checklist
    _stop mergemr "mergemr rule 11: PR head abc1234 was not verified; run /devagent:preship on it"
    cp "$CL" "$BATS_TEST_TMPDIR/cl"; cp "$ISSUE_DIR/STUCK" "$BATS_TEST_TMPDIR/stuck"
    _pin; _pass_report "Verdict: FAIL"; _record
    _refused "preship.md does not end with a PASS verdict"
    cmp "$CL" "$BATS_TEST_TMPDIR/cl"
    cmp "$ISSUE_DIR/STUCK" "$BATS_TEST_TMPDIR/stuck"
    _pass_report; _record                          # control: a passing report clears it
    _recorded
    assert_step "$CL" 20 ' ' mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
}
