# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154  # the variables are read by the bats files that load this helper; $status and $output are set by bats `run`
# tests/helpers/mergemr.bash — setup and helpers shared by the four test files of
# scripts/mergemr.sh, the merge step (#885). They were one file, tests/mergemr.bats,
# until #1034 split it along its section headings so CI can place the parts on
# different shards; every test moved verbatim. Load it after helpers/common.
#   tests/mergemr-rules.bats     entry and config, rules 1-18, rule 14's remedy text
#   tests/mergemr-merge.bats     rule 19 (the merge), on_merge, other backends, remedy
#                                execution, the real code backend, commands/mergemr.md,
#                                rule 17 for a head recorded by forward
#   tests/mergemr-checks.bats    required checks, CI NOT CHECKED (rule 20)
#   tests/mergemr-selfcert.bats  the self-certification scan and stop (rule 21)
#   tests/mergemr-gates.bats     the merge gates of mr.md (rule gate, #911); it came later
#
# Stub code backend (DEVAGENT_CODE_BACKEND_DIR): mr-view serves $MV_OUT ($MV_OUT_AFTER
# once a merge-mr call succeeded); merge-mr writes its argv to $MERGE_LOG (one
# `[elem]` line per element, then `--`) and exits $MERGE_RC; mr-state/issue-mrs answer
# from files under $STUB_DIR; every call is counted in $STUB_DIR/calls; mr-checks is an
# unknown verb (exit 2) unless a test serves $MC_OUT (#1097, _checks); mr-behind
# (#1077) logs its argv to $STUB_DIR/mr-behind.args and says the head is behind by 0,
# unless a test sets $STUB_BEHIND_OUT (the raw reply, empty included), $STUB_BEHIND_RC,
# $STUB_BEHIND_SLEEP or $STUB_BEHIND_REPO (_behind_origin). Stub issue
# backend: state-class from $STUB_DIR/sc.<num>, transition logged to $DEVAGENT_STUB_LOG.
# Fixture checklist: ship [x] 18, mergetoall 19, mergemr 20, updatewbs 21.

# #338: every loaded setup layer sources the hermetic-env guard (pins / git config / TZ / locale).
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hermetic-env.bash"

URL=https://github.com/acme/testproj/pull/77

setup() {
    devagent_test_setup
    export STATE="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    export CFG="$HOME/.claude/devagent/config.toml"
    export ISSUE_DIR="$DEVDOC_DIR/Issue-1"
    export CL="$ISSUE_DIR/checklist.md"
    export MM="$DEVAGENT_ROOT/scripts/mergemr.sh"
    export STUB_DIR="$DEVAGENT_TMP/stub"
    export MERGE_LOG="$STUB_DIR/merge.log"
    mkdir -p "$STUB_DIR"
    : > "$STUB_DIR/calls"

    # The PR head is a real commit on the issue branch, so remedy tests can run
    # preship-verified-head.sh (pin/record) against it.
    ( cd "$SOURCE_DIR" \
      && git checkout -q -b feat/1-x \
      && echo f1 > f1.txt && git add f1.txt && git commit -q -m f1 )
    PR_HEAD="$(git -C "$SOURCE_DIR" rev-parse HEAD)"; export PR_HEAD
    devagent_state_set "$STATE" branch "feat/1-x"
    devagent_state_set "$STATE" baseline_sha "$(git -C "$SOURCE_DIR" rev-parse main)"
    devagent_state_set "$STATE" mr_url "$URL"
    devagent_state_set "$STATE" verified_head "$PR_HEAD"
    devagent_config_set_bool "$CFG" "project.$TEST_PROJECT.permissions.merge_mr" true

    cat > "$CL" <<'EOF'
# Issue-1 — Workflow checklist

Template: standard
Created: 2026-05-19 14:00
Active revision: 1

## Revision 1

- [x]  0. pull
- [x]  2. draft
- [x]  4. scope
- [x]  5. improve
- [x]  6. prune
- [x]  7. tighten
- [x]  8. branch
- [x]  9. implement
- [x] 10. quality
- [x] 11. document
- [x] 12. commit
- [x] 13. analyze
- [x] 14. draftmr
- [x] 15. review
- [x] 16. redmr
- [x] 17. preship
- [x] 18. ship
- [-] 19. mergetoall
- [ ] 20. mergemr
- [ ] 21. updatewbs
- [ ] 22. impact
- [ ] 23. lessonslearned
- [ ] 24. cleanup

## Log
- 2026-05-19 14:00  pull: fixture seed
EOF

    mkdir -p "$DEVAGENT_TMP/fake-code" "$DEVAGENT_TMP/fake-issue"
    cat > "$DEVAGENT_TMP/fake-code/github.sh" <<'EOF'
#!/usr/bin/env bash
d="$STUB_DIR"; v="$1"; shift
printf '%s\n' "$v" >> "$d/calls"
case "$v" in
  mr-view)
    if [ -f "$d/merged" ]; then
      [ -z "${STUB_VIEW_AFTER_SLEEP:-}" ] || exec sleep "$STUB_VIEW_AFTER_SLEEP"
      if [ "${STUB_VIEW_AFTER_RC:-0}" != 0 ]; then echo "stub: re-read failed" >&2; exit "$STUB_VIEW_AFTER_RC"; fi
      cat "${MV_OUT_AFTER:-$MV_OUT}"
    else
      [ -z "${STUB_VIEW_SLEEP:-}" ] || exec sleep "$STUB_VIEW_SLEEP"
      if [ "${STUB_VIEW_RC:-0}" != 0 ]; then echo "gh: noise above" >&2; echo "HTTP 502: bad gateway" >&2; exit "$STUB_VIEW_RC"; fi
      cat "$MV_OUT"
    fi ;;
  merge-mr)
    printf '[%s]\n' "$@" >> "$MERGE_LOG"; printf -- '--\n' >> "$MERGE_LOG"
    [ -z "${STUB_MERGE_SLEEP:-}" ] || exec sleep "$STUB_MERGE_SLEEP"
    if [ "${MERGE_RC:-0}" != 0 ]; then printf '%s\n' "${STUB_MERGE_ERR:-stub: merge failed}" >&2; exit "$MERGE_RC"; fi
    [ "${2:-}" = --disable-auto ] || touch "$d/merged" ;;
  mr-state)
    printf '%s\n' "$1" >> "$d/mr-state.args"
    k="${1##*/}"
    [ -z "${STUB_MRSTATE_SLEEP:-}" ] || exec sleep "$STUB_MRSTATE_SLEEP"
    rc="$(cat "$d/mrstate.$k.rc" 2>/dev/null || echo "${STUB_MRSTATE_RC:-0}")"
    if [ "$rc" != 0 ]; then echo "stub: mr-state failed" >&2; exit "$rc"; fi
    cat "$d/mrstate.$k" 2>/dev/null || printf '%s\n' "${STUB_MRSTATE:-OPEN}" ;;
  issue-mrs)
    printf '%s\n' "$*" >> "$d/issue-mrs.args"
    if [ "${STUB_IM_RC:-0}" != 0 ]; then echo "stub: issue-mrs failed" >&2; exit "$STUB_IM_RC"; fi
    shift
    for n in "$@"; do printf 'issue\t%s\t%s\n' "$n" "$(cat "$d/im.$n" 2>/dev/null || echo none)"; done ;;
  mr-checks)
    [ -n "${MC_OUT:-}" ] || exit 2
    [ -z "${STUB_CHECKS_SLEEP:-}" ] || exec sleep "$STUB_CHECKS_SLEEP"
    if [ "${STUB_CHECKS_RC:-0}" != 0 ]; then echo "stub: mr-checks failed" >&2; exit "$STUB_CHECKS_RC"; fi
    cat "$MC_OUT" ;;
  mr-behind)
    printf '%s\n' "$*" >> "$d/mr-behind.args"
    [ -z "${STUB_BEHIND_SLEEP:-}" ] || exec sleep "$STUB_BEHIND_SLEEP"
    if [ "${STUB_BEHIND_RC:-0}" != 0 ]; then printf '%s\n' "${STUB_BEHIND_ERR-boom}" >&2; exit "$STUB_BEHIND_RC"; fi
    if [ -n "${STUB_BEHIND_OUT+set}" ]; then printf '%s' "$STUB_BEHIND_OUT"; exit 0; fi
    if [ -n "${STUB_BEHIND_REPO:-}" ]; then
      n="$(git -C "$STUB_BEHIND_REPO" rev-list --count "$3..refs/heads/$2")" || exit 1
      printf 'behind\t%s\t%s\n' "$n" "$(git -C "$STUB_BEHIND_REPO" rev-parse "refs/heads/$2")"
      exit 0
    fi
    printf 'behind\t0\t%040d\n' 0 ;;
  *) exit 2 ;;
esac
EOF
    chmod +x "$DEVAGENT_TMP/fake-code/github.sh"
    cp "$DEVAGENT_TMP/fake-code/github.sh" "$DEVAGENT_TMP/fake-code/gitlab.sh"
    export DEVAGENT_CODE_BACKEND_DIR="$DEVAGENT_TMP/fake-code"

    cat > "$DEVAGENT_TMP/fake-issue/github.sh" <<'EOF'
#!/usr/bin/env bash
v="$1"; shift
echo "issue/github $v $*" >> "$DEVAGENT_STUB_LOG"
case "$v" in
  state-class)
    f="$STUB_DIR/sc.$2"
    [ -f "$f" ] || { echo "stub: no tracker state for #$2" >&2; exit 1; }
    cat "$f" ;;
esac
exit 0
EOF
    chmod +x "$DEVAGENT_TMP/fake-issue/github.sh"
    export DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_TMP/fake-issue"

    _view
}
teardown() { devagent_test_teardown; }

# _view [key=value ...]: write an mr-view reply to $MV_OUT (out=after writes
# $MV_OUT_AFTER instead). checks: space-separated <kind>:<name> (pass|pending|fail),
# empty = no checks; a pass line has three fields, as a backend that prints no
# conclusion writes it. rchecks (#1097): `;`-separated <kind>|<name>[|<CONCLUSION>],
# for a name with a space and a line with its conclusion (the fourth field, left out
# when <CONCLUSION> is). closes/trailers: `;`-separated. commits: "<total> <read>".
_view() {
    local -A f=([state]=open [head]="$PR_HEAD" [checks]="pass:ci" [rchecks]="" [draft]=false [base]=main
                [mergeable]=MERGEABLE [mergestate]=CLEAN [automerge]=off [queue]=false
                [number]=77 [title]="Add the thing" [mergecommit]=- [commits]="1 1"
                [closes]="" [trailers]="Signed-off-by: Tess <tess@example.com>" [out]="")
    local kv c item path="$DEVAGENT_TMP/view.txt" k kind name concl
    for kv in "$@"; do f[${kv%%=*}]="${kv#*=}"; done
    if [ "${f[out]}" = after ]; then path="$DEVAGENT_TMP/view-after.txt"; export MV_OUT_AFTER="$path"
    else export MV_OUT="$path"; fi
    {
        printf 'state\t%s\nhead\t%s\n' "${f[state]}" "${f[head]}"
        for c in ${f[checks]}; do
            if [ "${c%%:*}" = fail ]; then printf 'fail\t%s\t-\tFAILURE\n' "${c#*:}"
            else printf '%s\t%s\t-\n' "${c%%:*}" "${c#*:}"; fi
        done
        IFS=';' read -ra items <<<"${f[rchecks]}"
        for item in "${items[@]}"; do
            [ -n "$item" ] || continue
            IFS='|' read -r kind name concl <<<"$item"
            if [ -n "$concl" ]; then printf '%s\t%s\t-\t%s\n' "$kind" "$name" "$concl"
            else printf '%s\t%s\t-\n' "$kind" "$name"; fi
        done
        for k in draft base mergeable mergestate automerge queue number title mergecommit; do
            [ "${f[$k]}" = OMIT ] || printf '%s\t%s\n' "$k" "${f[$k]}"
        done
        IFS=';' read -ra items <<<"${f[closes]}"
        for item in "${items[@]}"; do [ -z "$item" ] || printf 'closes\t%s\t%s\n' "${item% *}" "${item##* }"; done
        IFS=';' read -ra items <<<"${f[trailers]}"
        for item in "${items[@]}"; do [ -z "$item" ] || printf 'trailer\t%s\n' "$item"; done
        printf 'commits\t%s\t%s\n' "${f[commits]% *}" "${f[commits]#* }"
    } > "$path"
}

_run()      { run "$MM" "$TEST_PROJECT" </dev/null; }
_calls()    { grep -cx "$1" "$STUB_DIR/calls" || true; }
# merge calls that would merge (not the --disable-auto form)
_merges()   { [ -f "$MERGE_LOG" ] || { echo 0; return; }; grep -c -- '^\[--match-head-commit\]$' "$MERGE_LOG" || true; }
_reason()   { sed -n 's/^Reason:[[:space:]]*//p' "$ISSUE_DIR/STUCK"; }
_mrlog()    { grep -E '^- [0-9-]+ [0-9:]+  mergemr: ' "$CL" | sed -E 's/^- [0-9-]+ [0-9:]+  mergemr: //'; }
_transitions() { grep -c 'transition' "$DEVAGENT_STUB_LOG" || true; }
_set()      { devagent_config_set "$CFG" "project.$TEST_PROJECT.$1" "$2"; }
_setb()     { devagent_config_set_bool "$CFG" "project.$TEST_PROJECT.$1" "$2"; }

# _wait_is <rule> <reason>: exit 0, row [?], the waiting line printed and logged, no STUCK.
_wait_is() {
    echo "status=$status output=$output" >&2
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '?' mergemr
    [[ "$output" == *"mergemr: waiting ($1): $2"* ]]
    _mrlog | grep -qxF "waiting ($1): $2"
    [ ! -e "$ISSUE_DIR/STUCK" ]
}

# _stop_is <rule> <text>: exit 1, row [!], STUCK with `mergemr rule <N>: <text>`.
_stop_is() {
    echo "status=$status output=$output" >&2
    [ "$status" -eq 1 ]
    assert_step "$CL" 20 '!' mergemr
    [ -f "$ISSUE_DIR/STUCK" ]
    echo "reason=[$(_reason)]" >&2
    [ "$(_reason)" = "mergemr rule $1: $2" ]
    grep -qE '^Step:[[:space:]]+20 mergemr$' "$ISSUE_DIR/STUCK"
}

_deps() {
    local d out="" sep=""
    for d in "$@"; do out+="$sep\"$d\""; sep=", "; done
    printf '[Issue-1]\ndepends_on = [%s]\n' "$out" > "$HOME/.claude/devagent/state/$TEST_PROJECT.depends.toml"
}
# merge_mr=false so a satisfied dependency set stops at rule 8, whatever comes later.
_dep_url() { devagent_state_set "$STATE" "context.$1.mr_url" "https://github.com/acme/testproj/pull/${1##*-}"; }

# A tracker with no state-class (jira, gitlab, custom answer `usage`, exit 2; 78 is
# "not implemented"): the stub mirrors that. Path (2) is GitHub-only, so no issue-mrs.
_jira_tracker() {
    _set issue_source.backend jira
    _set issue_source.repo ACME
    cat > "$DEVAGENT_TMP/fake-issue/jira.sh" <<'EOF2'
#!/usr/bin/env bash
v="$1"; shift
echo "issue/jira $v $*" >> "$DEVAGENT_STUB_LOG"
case "$v" in
  state-class) echo "usage: jira.sh <verb> ..." >&2; exit "${STUB_JIRA_SC_RC:-2}" ;;
esac
exit 0
EOF2
    chmod +x "$DEVAGENT_TMP/fake-issue/jira.sh"
}
JIRA_R7="cannot read Issue-2 tracker state on jira; merge order is yours: record its PR as [context.Issue-2].mr_url, or merge by hand, then mark this step [x] with /devagent:checklist-mark"

R14_TODAY="merge it forward, run rebaseline.sh, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
R14_LIGHT="merge it forward keeping both sides' lines, run rebaseline.sh, push, then run preship-verified-head.sh forward"

# _r14_origin: a bare origin whose main and the PR head (verified_head) each add a
# different ## [Unreleased] entry to CHANGELOG.md; the forge says CONFLICTING.
_r14_origin() {
    ORIGIN="$DEVAGENT_TMP/origin.git" UPWC="$DEVAGENT_TMP/upwc"
    git -c init.defaultBranch=main init -q --bare "$ORIGIN"
    ( cd "$SOURCE_DIR" && git checkout -q main \
      && printf '# Changelog\n\n## [Unreleased]\n\n## [1.0.0]\n- old\n' > CHANGELOG.md \
      && git add CHANGELOG.md && git commit -q -m changelog \
      && git remote add origin "$ORIGIN" && git push -q origin main && git fetch -q origin \
      && git checkout -q feat/1-x && git rebase -q main \
      && sed -i '/^## \[Unreleased\]$/a - ours entry' CHANGELOG.md && git commit -q -am ours )
    PR_HEAD="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    devagent_state_set "$STATE" verified_head "$PR_HEAD"
    git clone -q -b main "$ORIGIN" "$UPWC"
    ( cd "$UPWC" && git config user.email u@example.com && git config user.name U \
      && sed -i '/^## \[Unreleased\]$/a - theirs entry' CHANGELOG.md && git commit -q -am theirs \
      && git push -q origin main )
    printf '# Issue-1 MR\n\nA change.\n' > "$ISSUE_DIR/mr.md"
    _view head="$PR_HEAD" mergeable=CONFLICTING mergestate=DIRTY
}

# _bh_text <n> <tip> [head] [base]: rule 14's behind stop (#1077).
_bh_text() {
    local head="${3:-$PR_HEAD}"
    printf '%s' "${4:-main} moved to ${2:0:7}, which head ${head:0:7} does not contain (behind by $1); $R14_TODAY"
}

# _behind_origin (#1077): a bare origin whose main has one commit the PR head lacks and
# that does not conflict (BASE_TIP). It holds the PR head too, and the stub's mr-behind
# counts in it for whatever head it is handed, so a remedy that leaves the base's tip
# out, or never pushes, is still behind.
_behind_origin() {
    local wc="$DEVAGENT_TMP/behind-wc"
    STUB_BEHIND_REPO="$DEVAGENT_TMP/behind-origin.git"; export STUB_BEHIND_REPO
    git -c init.defaultBranch=main init -q --bare "$STUB_BEHIND_REPO"
    ( cd "$SOURCE_DIR" && git remote add origin "$STUB_BEHIND_REPO" \
      && git push -q origin main feat/1-x && git fetch -q origin )
    git clone -q -b main "$STUB_BEHIND_REPO" "$wc"
    ( cd "$wc" && git config user.email u@example.com && git config user.name U \
      && echo up > up.txt && git add up.txt && git commit -q -m up && git push -q origin main )
    BASE_TIP="$(git -C "$wc" rev-parse HEAD)"
}

_mf() {   # _mf <verify-literal|-> <append_only-literal|->
    {
        printf '\n[project.%s.merge_forward]\n' "$TEST_PROJECT"
        [ "$1" = - ] || printf 'verify = %s\n' "$1"
        [ "$2" = - ] || printf 'append_only = %s\n' "$2"
    } >> "$CFG"
}

# _argv <elem>...: the MERGE_LOG text of one merge-mr call with these argv elements.
_argv() { printf '[%s]\n' "$@"; echo --; }

_marker() { grep -E '^- [0-9-]+ [0-9:]+  sync: .* merged' "$CL" | sed -E 's/^- [0-9-]+ [0-9:]+  //'; }

_gitlab() { _set code_source.backend gitlab; }

# _preship: the post-ship preship's two script calls around the report (preship.md).
_preship() {
    run "$DEVAGENT_ROOT/scripts/preship-verified-head.sh" pin "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    _pass_report
    run "$DEVAGENT_ROOT/scripts/preship-verified-head.sh" record "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 0 ]
}

R17_FWD_RECIPE="re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"

# _no_checks_past_grace: the PR head reports no checks, and the grace has run out.
_no_checks_past_grace() {
    _view checks=""
    devagent_state_set "$STATE" ci_seen_head "$PR_HEAD"
    devagent_state_set "$STATE" ci_seen_at 1000
}

GBT="Git Bash tagged files"
# `[project.<p>] required_checks` names the check runs the merge needs: each must be
# `pass` + SUCCESS at the verified head. The default fixture stays key-less, and its
# `pass ci -` line is the ordinary check that prints no conclusion.
RC_BAD_REMEDY="re-run the job on the forge and run /devagent:unstuck, or fix it, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
RC_MISSING_REMEDY="start it on the forge and run /devagent:unstuck, or push a head that runs it, then run /devagent:preship"

# _proj_key <key> <toml value>: insert `<key> = <value>` right after the
# [project.$TEST_PROJECT] header (`_toml.py set` stores an array as a string). Fails
# unless exactly one header took the insert: an edit that no-ops must not pass.
_proj_key() {
    local line out="" n=0
    while IFS= read -r line; do
        out+="$line"$'\n'
        if [ "$line" = "[project.$TEST_PROJECT]" ]; then out+="$1 = $2"$'\n'; n=$((n + 1)); fi
    done < "$CFG"
    [ "$n" -eq 1 ] || { echo "_proj_key: [project.$TEST_PROJECT] matched $n header lines in $CFG" >&2; return 1; }
    printf '%s' "$out" > "$CFG"
}

# _req '<toml array>': required_checks, read back as an array of strings.
_req() {
    _proj_key required_checks "$1"
    python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" get-list "$CFG" "project.$TEST_PROJECT.required_checks" >/dev/null \
        || { echo "_req: get-list does not read required_checks as an array" >&2; return 1; }
}

# _past_grace: the head's grace clock ran out long ago.
_past_grace() {
    devagent_state_set "$STATE" "context.Issue-1.ci_seen_head" "$PR_HEAD"
    devagent_state_set "$STATE" "context.Issue-1.ci_seen_at" 1000
}

_unstuck() {
    run bash "$DEVAGENT_ROOT/scripts/checklist-unstuck.sh" --pending "$ISSUE_DIR"
    [ "$status" -eq 0 ]
}

# _next_run_merges <head>: the PR merges on the next run, at <head>.
_next_run_merges() {
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    echo "status=$status output=$output" >&2
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    [ "$(_merges)" -eq 1 ]
    grep -qxF "[$1]" "$MERGE_LOG"
}

R12_REQ="merges only when every required check is successful"

# _nc <why> [<names>]: rule 20's text. _nc_mark: the same where the step cannot read
# the PR's state, so the remedy also marks the row.
_nc() {
    printf '%s' "CI NOT CHECKED: $1; required check ${2:-$GBT} cannot be read on this code backend; check it by hand, merge the PR by hand, then run /devagent:unstuck"
}
# A project with required checks on a code backend that cannot report checks stops
# [!], whatever merge_mr says: nothing there can say a required check succeeded. The
# gitlab stub has no mr-checks (exit 2) until _checks serves one.
_nc_mark() { printf '%s and mark this step [x] with /devagent:checklist-mark' "$(_nc "$@")"; }

# _mark_x: the remedy's last step where no run can see the hand merge.
_mark_x() {
    run bash "$DEVAGENT_ROOT/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" mergemr x
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
}

# _checks [<kind>|<name>[|<CONCLUSION>] ...]: the stub answers mr-checks from $MC_OUT:
# an open PR at $PR_HEAD with these check lines (the fields of _view's rchecks).
_checks() {
    local item kind name concl
    export MC_OUT="$STUB_DIR/checks.txt"
    {
        printf 'state\topen\nhead\t%s\n' "$PR_HEAD"
        for item in "$@"; do
            IFS='|' read -r kind name concl <<<"$item"
            if [ -n "$concl" ]; then printf '%s\t%s\t-\t%s\n' "$kind" "$name" "$concl"
            else printf '%s\t%s\t-\n' "$kind" "$name"; fi
        done
    } > "$MC_OUT"
}

# _custom: the project's code backend is the shipped scripts/code/custom.sh (exit 78
# on mr-state), behind a wrapper that counts the call.
_custom() {
    cat > "$DEVAGENT_TMP/fake-code/custom.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >> "\$STUB_DIR/calls"
exec "$DEVAGENT_ROOT/scripts/code/custom.sh" "\$@"
EOF
    chmod +x "$DEVAGENT_TMP/fake-code/custom.sh"
    _set code_source.backend custom
}

WF=.github/workflows/ci.yml
# A PR whose diff (baseline_sha..verified_head) changes a CI workflow file, a path a
# project lists in required_checks_paths, or a Git Bash tag line the base already had
# can change what its own required checks measure. With required_checks set the step
# stops [!] at rule 21 just before its merge call, until the operator records the
# review for that head in <issue-dir>/.devagent-selfcert-ack. It never stops under
# merge_mr = false: rule 8's [?] names the paths there.
TAGLINE='# bats file_tags=gitbash'
R12_SC="merges only when an operator has acknowledged its self-certifying diff"

# _sc_put <path> <line>...: write <path> in the issue tree, one argument per line.
_sc_put() {
    local p="$SOURCE_DIR/$1"; shift
    mkdir -p "$(dirname "$p")"
    printf '%s\n' "$@" > "$p"
}

# _sc_commit: commit every change in the issue tree. SC_AT is the new commit.
_sc_commit() {
    ( cd "$SOURCE_DIR" && git add -A && git commit -q -m "$1" )
    SC_AT="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
}

# _sc_base: the changes so far are the base's. Commits them and records the commit
# as baseline_sha (SC_BASE).
_sc_base() {
    _sc_commit base
    SC_BASE="$SC_AT"
    devagent_state_set "$STATE" baseline_sha "$SC_BASE"
}

# _sc_head [_view key=value ...]: the changes since are the PR's. Commits them as the
# PR head, verified, with the required check successful.
_sc_head() {
    _sc_commit head
    PR_HEAD="$SC_AT"
    devagent_state_set "$STATE" verified_head "$PR_HEAD"
    _view head="$PR_HEAD" rchecks="pass|$GBT|SUCCESS" "$@"
}

# _sc_text <paths>: rule 21's text for a diff nobody acknowledged. _sc_unknown <why>:
# its text when the diff cannot be read.
_sc_text() {
    local base="${SC_BASE:-$(git -C "$SOURCE_DIR" rev-parse main)}"
    printf '%s' "self-certifying diff: $1 changed in ${base:0:7}..${PR_HEAD:0:7}, so this PR can change what its required checks measure. Operator only (reviewed workflow change only): record the review in $ISSUE_DIR/.devagent-selfcert-ack as commands/mergemr.md \"Escapes\" describes, then /devagent:unstuck"
}
_sc_unknown() { printf '%s' "self-certifying diff unknown: $1; fix that, then run /devagent:unstuck"; }

# _ack <text>: the acknowledgment file holds <text>, then a newline.
_ack() { printf '%s\n' "$1" > "$ISSUE_DIR/.devagent-selfcert-ack"; }

# _sc_acked <reason> [<paths>]: the line an acknowledged run prints and logs.
_sc_acked() { printf '%s' "self-certifying diff acknowledged at ${PR_HEAD:0:7}: ${2:-$WF} — $1"; }

# _sc_origin: a bare origin (SC_ORIGIN) that holds main and the issue branch and
# serves a partial clone.
_sc_origin() {
    SC_ORIGIN="$DEVAGENT_TMP/origin.git"
    git -c init.defaultBranch=main init -q --bare "$SC_ORIGIN"
    git -C "$SC_ORIGIN" config uploadpack.allowFilter true
    git -C "$SOURCE_DIR" push -q "$SC_ORIGIN" main feat/1-x
}
