#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/devdoc-sync-entry.bats — #1365: the devDoc sync merges WBS rows, ownership
# records and pothole register entries by entry (_devdoc_sync_entry in
# scripts/lib/devdoc-repo.sh, through scripts/lib/devdoc-merge.py), over a real bare
# origin and two clones (tests/helpers/devdoc-sync.bash): A stands in for the other
# machine, B for this one. Conflicted merges are merged by entry in push mode
# (cleanup) only; a clean merge's both-changed WBS.md in both modes, keeping git's
# result when the entry merge would refuse or fails. Every leg but one is a sync over
# git clones (the CRLF and path legs need Git Bash), and the merger's manifest-path
# leg needs an MSYS mktemp -d path, so the file carries the gitbash tag.
#
# Helpers:
#   _w <leaf-one> [<extra>…]   the seed WBS.md with Leaf one's line replaced (empty:
#                              dropped) and <extra> lines appended at the end
#   _wmv first|last            the seed with Leaf one moved under Epic B
#   _seed <path> <text>        A commits <text> to <path> and pushes; B fast-forwards
#   _refuses <token> [<mode>]  the sync warns with <token> and changes nothing
#   _pconfig, _prun [<mode>]   a config naming proj's register layers, and sync_run
#                              with template_resolve.sh (config, potholes.sh) loaded
#                              as cleanup has it
#   _three <path>              origin's, HEAD's and the worktree's <path> are equal;
#                              prints it
#   _count <text> <needle>     how many lines of <text> hold <needle>
#   _gittree                   the tree git's own merge-tree gives for HEAD^1 HEAD^2
bats_require_minimum_version 1.5.0
load 'helpers/devdoc-sync'

setup() {
    R="$(mktemp -d -t devdoc-sync-entry-XXXXXX)"
    export DEVAGENT_ROOT="$BATS_TEST_DIRNAME/.."
    unset DEVAGENT_DEVDOC_LOCK_TOKEN DEVAGENT_DEVDOC_MERGE
    export DEVAGENT_DEVDOC_LOCK_TIMEOUT=2
    sync_fixture "$R"
    _seed proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w}')"
}
teardown() { chmod -R u+w "$R" 2>/dev/null || true; rm -rf "$R"; }

_w() {
    local one="$1"; shift
    printf '%s\n' '# proj WBS' '- [ ] Epic A'
    [ -z "$one" ] || printf '%s\n' "$one"
    printf '%s\n' '  - [ ] Leaf three {issue: Issue-3, est: 1w}' '- [ ] Epic B' \
        '  - [ ] Leaf two {issue: Issue-2, est: 1w}' '  - [ ] Leaf four {issue: Issue-4, est: 1w}'
    [ "$#" -eq 0 ] || printf '%s\n' "$@"
}
_wmv() {
    local one='  - [ ] Leaf one {issue: Issue-1, est: 1w}'
    printf '%s\n' '# proj WBS' '- [ ] Epic A' '  - [ ] Leaf three {issue: Issue-3, est: 1w}' '- [ ] Epic B'
    [ "$1" != first ] || printf '%s\n' "$one"
    printf '%s\n' '  - [ ] Leaf two {issue: Issue-2, est: 1w}' '  - [ ] Leaf four {issue: Issue-4, est: 1w}'
    [ "$1" != last ] || printf '%s\n' "$one"
}
_seed() {
    sync_other "$1" "$2" "seed $1"
    git -C "$SYNC_B" pull -q --ff-only origin main 2>/dev/null
}
_refuses() {
    local before after
    before="$(sync_snapshot "$SYNC_B")"
    sync_run "$SYNC_B_DOC" Issue-7 30 ${2:+"$2"}
    [ "$SYNC_RC" = 1 ] || { echo "rc=$SYNC_RC outcome=$SYNC_OUTCOME line=$SYNC_LINE" >&2; return 1; }
    [ "$SYNC_REASON" = "$1" ] || { echo "reason=$SYNC_REASON (want $1): $SYNC_LINE" >&2; return 1; }
    after="$(sync_snapshot "$SYNC_B")"
    [ "$after" = "$before" ] || { echo "snapshot changed:" >&2; diff <(echo "$before") <(echo "$after") >&2; return 1; }
}
_pconfig() {
    mkdir -p "$R/home/.claude/devagent"
    printf '%s\n' '[project.proj]' "devdoc_dir = \"$SYNC_B_DOC\"" '' '[project.proj.paths]' \
        "potholes_workflow = \"$SYNC_B/templates/potholes.md\"" > "$R/home/.claude/devagent/config.toml"
}
_prun() {
    local out="$BATS_TEST_TMPDIR/prun.out" rc=0
    SYNC_RC="" SYNC_OUTCOME="" SYNC_REASON="" SYNC_LINE=""
    HOME="$R/home" "$BASH" -c '
        set -euo pipefail
        . "$DEVAGENT_ROOT/scripts/lib/io.sh"
        . "$DEVAGENT_ROOT/scripts/lib/template_resolve.sh"
        . "$DEVAGENT_ROOT/scripts/lib/devdoc-repo.sh"
        cd "$1"
        r=0
        devdoc_sync "$1" Issue-7 30 ${3:+"$3"} || r=$?
        printf "%s\0" "$r" "$DEVDOC_SYNC_OUTCOME" "$DEVDOC_SYNC_REASON" "$DEVDOC_SYNC_LINE" > "$2"
    ' _ "$SYNC_B_DOC" "$out" "${1:-}" 2>"$BATS_TEST_TMPDIR/prun.err" || rc=$?
    [ "$rc" -eq 0 ] || { echo "_prun: the driver exited $rc" >&2; cat "$BATS_TEST_TMPDIR/prun.err" >&2; return 1; }
    { IFS= read -r -d '' SYNC_RC; IFS= read -r -d '' SYNC_OUTCOME
      IFS= read -r -d '' SYNC_REASON; IFS= read -r -d '' SYNC_LINE; } < "$out" || true
}
_three() {
    local o h w
    o="$(git -C "$SYNC_ORIGIN" show "main:$1")"; h="$(git -C "$SYNC_B" show "HEAD:$1")"; w="$(cat "$SYNC_B/$1")"
    [ "$o" = "$h" ] || { echo "origin and HEAD differ at $1" >&2; return 1; }
    [ "$h" = "$w" ] || { echo "HEAD and the worktree differ at $1" >&2; return 1; }
    printf '%s\n' "$h"
}
_count() { grep -cF -- "$2" <<<"$1" || true; }
_gittree() { git -C "$SYNC_B" merge-tree --write-tree HEAD^1 HEAD^2 | head -n 1; }
_merged_ok() {   # outcome merged, rc 0, origin = HEAD, a clean worktree
    [ "$SYNC_OUTCOME" = merged ] || { echo "outcome=$SYNC_OUTCOME reason=$SYNC_REASON line=$SYNC_LINE" >&2; return 1; }
    [ "$SYNC_RC" = 0 ] || { echo "rc=$SYNC_RC line=$SYNC_LINE" >&2; return 1; }
    [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" ]
    [ -z "$(git -C "$SYNC_B" status --porcelain)" ]
}
_body() { git -C "$SYNC_B" log -1 --format=%b; }
_crlf() { python3 -I -c 'import sys; d = sys.stdin.buffer.read(); print(d.count(b"\r\n"), d.count(b"\n"))'; }
# Two priorities on one row: base P3, A (theirs) P2, B (here) P1.
_two_priorities() {
    sync_fixture "$R/p"
    _seed proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P3}')"
    sync_other proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P2}')" 'A: P2'
    sync_commit "$SYNC_B" proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P1}')" 'B: P1'
}
# _reg <tok> [<line>…] — a register: one section, an entry citing <tok>-7, then <line>s.
_reg() {
    local tok="$1"; shift
    printf '%s\n' '# Pothole register' '' '## Section one' "- an entry ($tok-7)." "$@"
}
# _register_conflict <path> <tok> — a seeded register to which A and B each append.
_register_conflict() {
    _seed "$1" "$(_reg "$2")"
    sync_other "$1" "$(_reg "$2" "- from A ($2-8).")" "A: $1"
    sync_commit "$SYNC_B" "$1" "$(_reg "$2" "- from B ($2-9).")" "B: $1"
}
_pcheck() { ( . "$DEVAGENT_ROOT/scripts/lib/potholes.sh"; potholes_file_check "$1" "$2" ); }

@test "#1365 sync: different keys of one row merged and pushed" {
    sync_other proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P1}')" 'A: priority'
    sync_commit "$SYNC_B" proj/WBS.md "$(_w '  - [x] Leaf one {issue: Issue-1, est: 1w, status_src: tracker}')" 'B: done'
    sync_run "$SYNC_B_DOC" Issue-7 30
    _merged_ok
    w="$(_three proj/WBS.md)"
    [ "$(_count "$w" 'issue: Issue-1')" = 1 ]
    row="$(grep -F 'issue: Issue-1' <<<"$w")"
    [[ "$row" == '  - [x] Leaf one {'* && "$row" == *'priority: P1'* && "$row" == *'status_src: tracker'* ]]
    [ "$(_body)" = 'Merged by entry: proj/WBS.md' ]
    [ "$(git -C "$SYNC_B" log -1 --format=%s)" = 'devdoc: merge origin/main into main (Issue-7 cleanup)' ]
}

@test "#1365 sync: two priorities refuse naming file issue and key, nothing changed" {
    _two_priorities
    _refuses conflict
    [[ "$SYNC_LINE" == *"conflicts in proj/WBS.md: Issue-1 priority: 'P1' here, 'P2' on origin/main"* ]]
    [[ "$SYNC_LINE" == *"by hand"* ]]
}

@test "#1365 sync: a conflict in another file refuses as today" {
    _seed shared.md 'shared seed'
    sync_other shared.md 'shared from A' 'A: shared'
    sync_other proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P2}')" 'A: P2'
    sync_commit "$SYNC_B" shared.md 'shared from B' 'B: shared'
    sync_commit "$SYNC_B" proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P1}')" 'B: P1'
    _refuses conflict
    [[ "$SYNC_LINE" == *"conflicts in proj/WBS.md, shared.md. "* ]]
    [[ "$SYNC_LINE" == *"Merge origin/main into main by hand"* ]]
}

@test "#1365 sync: a register conflict without potholes.sh loaded refuses as today" {
    _register_conflict templates/potholes.md 'proj Issue'
    _refuses conflict
    [[ "$SYNC_LINE" == *"conflicts in templates/potholes.md. "* ]]
}

@test "#1365 sync: a moved row with no conflict in WBS.md is merged by entry when a register conflicts" {
    _pconfig
    _register_conflict templates/potholes.md 'proj Issue'
    sync_other proj/WBS.md "$(_wmv last)" 'A: move Leaf one'
    sync_commit "$SYNC_B" proj/WBS.md "$(_wmv first)" 'B: move Leaf one'
    # git alone: the register conflicts, WBS.md does not and holds the row twice
    git -C "$SYNC_B" fetch -q origin
    t="$(git -C "$SYNC_B" merge-tree --write-tree --name-only HEAD origin/main)" || true
    [ "$(sed -n 2p <<<"$t")" = templates/potholes.md ]
    [ "$(sed -n 3p <<<"$t")" = "" ]
    [ "$(_count "$(git -C "$SYNC_B" show "$(head -n 1 <<<"$t"):proj/WBS.md")" 'issue: Issue-1')" = 2 ]
    _prun
    _merged_ok
    [ "$(_count "$(_three proj/WBS.md)" 'issue: Issue-1')" = 1 ]
    r="$(_three templates/potholes.md)"
    [ "$(_count "$r" '- from A (proj Issue-8).')" = 1 ]
    [ "$(_count "$r" '- from B (proj Issue-9).')" = 1 ]
    [ "$(_body)" = 'Merged by entry: proj/WBS.md, templates/potholes.md' ]
}

@test "#1365 sync: WBS, ownership and both registers merged in one sync" {
    _pconfig
    local H='{"devagent_wbs_ownership": 1}'
    _r() { printf '{"issue": "%s", "key": "est", "value": "%s", "src": "%s"}\n' "$@"; }
    _w4() {   # Leaf one's and Leaf two's estimates
        printf '%s\n' '# proj WBS' '- [ ] Epic A' "  - [ ] Leaf one {issue: Issue-1, est: $1, est_src: $2}" \
            "  - [ ] Leaf two {issue: Issue-2, est: $3, est_src: $4}"
    }
    _seed proj/WBS.md "$(_w4 1w derived 1w derived)"
    _seed proj/WBS-ownership.jsonl "$(printf '%s\n' "$H"; _r Issue-1 1w derived; _r Issue-2 1w derived)"
    _seed templates/potholes.md "$(_reg 'proj Issue')"
    _seed proj/templates/potholes.md "$(_reg Issue)"
    sync_other templates/potholes.md "$(_reg 'proj Issue' '- from A (proj Issue-8).')" 'A: workflow register'
    sync_other proj/templates/potholes.md "$(_reg Issue '- from A (Issue-8).')" 'A: project register'
    sync_commit "$SYNC_B" templates/potholes.md "$(_reg 'proj Issue' '- from B (proj Issue-9).')" 'B: workflow register'
    sync_commit "$SYNC_B" proj/templates/potholes.md "$(_reg Issue '- from B (Issue-9).')" 'B: project register'
    sync_other proj/WBS.md "$(_w4 3d confirmed 1w derived)" 'A: Issue-1 estimate'
    sync_other proj/WBS-ownership.jsonl "$(printf '%s\n' "$H"; _r Issue-1 3d confirmed; _r Issue-2 1w derived)" 'A: Issue-1 record'
    sync_commit "$SYNC_B" proj/WBS.md "$(_w4 1w derived 2d confirmed)" 'B: Issue-2 estimate'
    sync_commit "$SYNC_B" proj/WBS-ownership.jsonl "$(printf '%s\n' "$H"; _r Issue-1 1w derived; _r Issue-2 2d confirmed)" 'B: Issue-2 record'
    _prun
    _merged_ok
    [ "$(_body)" = 'Merged by entry: proj/WBS-ownership.jsonl, proj/WBS.md, proj/templates/potholes.md, templates/potholes.md' ]
    # each file through its own reader
    _three proj/WBS.md > "$BATS_TEST_TMPDIR/wbs"
    python3 -I -X utf8 -c '
import importlib.util as u, sys
s = u.spec_from_file_location("p", sys.argv[1]); p = u.module_from_spec(s); s.loader.exec_module(p)
d = p.read_wbs(open(sys.argv[2], "rb").read().decode("utf-8"), "x")
got = {r.meta["issue"]: (r.meta.get("est"), r.meta.get("est_src")) for r in d.rows if r.meta.get("issue")}
want = {"Issue-1": ("3d", "confirmed"), "Issue-2": ("2d", "confirmed")}
sys.exit(0 if got == want else "rows: %r" % got)' "$DEVAGENT_ROOT/scripts/lib/devdoc-merge.py" "$BATS_TEST_TMPDIR/wbs"
    _three proj/WBS-ownership.jsonl > "$BATS_TEST_TMPDIR/own"
    python3 -I -X utf8 -c '
import importlib.util as u, sys
s = u.spec_from_file_location("e", sys.argv[1]); e = u.module_from_spec(s); s.loader.exec_module(e)
r = e.load_record(sys.argv[2])
want = {(("issue", "Issue-1"), "est"): ("3d", "confirmed"), (("issue", "Issue-2"), "est"): ("2d", "confirmed")}
sys.exit(0 if r.status == "ok" and r.entries == want else "record: %s %r" % (r.status, r.entries))' "$DEVAGENT_ROOT/scripts/lib/wbs-estimate.py" "$BATS_TEST_TMPDIR/own"
    for p in templates/potholes.md proj/templates/potholes.md; do
        r="$(_three "$p")"
        [ "$(_count "$r" 'from A (')" = 1 ]
        [ "$(_count "$r" 'from B (')" = 1 ]
    done
    _three templates/potholes.md > "$BATS_TEST_TMPDIR/wf"; _pcheck workflow "$BATS_TEST_TMPDIR/wf"
    _three proj/templates/potholes.md > "$BATS_TEST_TMPDIR/pr"; _pcheck project "$BATS_TEST_TMPDIR/pr"
}

@test "#1365 sync: after a hand merge of a refused sync the next sync pushes" {
    _two_priorities
    _refuses conflict
    git -C "$SYNC_B" merge -q origin/main >/dev/null 2>&1 || true
    _w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P1}' > "$SYNC_B/proj/WBS.md"
    git -C "$SYNC_B" add proj/WBS.md
    git -C "$SYNC_B" commit -q --no-edit
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_OUTCOME" = pushed ] || { echo "$SYNC_OUTCOME: $SYNC_LINE" >&2; false; }
    [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" ]
}

@test "#1365 sync: no-push mode refuses an eligible conflict as before" {
    _two_priorities
    _refuses conflict no-push
    [[ "$SYNC_LINE" == *"merging origin/main conflicts in proj/WBS.md. This step uses this machine's copy; the next cleanup syncs again." ]]
}

@test "#1365 sync: CRLF WBS.md stays CRLF under core.autocrlf=true" {
    sync_fixture "$R/c"
    _crw() { _w "$1" | sed 's/$/\r/'; }
    _crw '  - [ ] Leaf one {issue: Issue-1, est: 1w}' > "$SYNC_A/proj/WBS.md"
    git -C "$SYNC_A" commit -q -am 'A: CRLF seed'; git -C "$SYNC_A" push -q origin main 2>/dev/null
    git -C "$SYNC_B" pull -q --ff-only origin main 2>/dev/null
    _crw '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P1}' > "$SYNC_A/proj/WBS.md"
    git -C "$SYNC_A" commit -q -am 'A: priority'; git -C "$SYNC_A" push -q origin main 2>/dev/null
    _crw '  - [x] Leaf one {issue: Issue-1, est: 1w, status_src: tracker}' > "$SYNC_B/proj/WBS.md"
    git -C "$SYNC_B" commit -q -am 'B: done'
    [ "$(git -C "$SYNC_B" cat-file blob HEAD:proj/WBS.md | _crlf)" = '7 7' ]
    git -C "$SYNC_B" config core.autocrlf true
    sync_run "$SYNC_B_DOC" Issue-7 30
    _merged_ok
    [ "$(_body)" = 'Merged by entry: proj/WBS.md' ]
    [ "$(git -C "$SYNC_B" cat-file blob HEAD:proj/WBS.md | _crlf)" = '7 7' ]
    [ "$(git -C "$SYNC_ORIGIN" cat-file blob main:proj/WBS.md | _crlf)" = '7 7' ]
    [ "$(_count "$(git -C "$SYNC_B" show HEAD:proj/WBS.md)" 'issue: Issue-1')" = 1 ]
}

@test "#1365 sync: a merger past its time bound refuses as a failure and changes nothing" {
    _two_priorities
    printf 'import time\ntime.sleep(60)\n' > "$BATS_TEST_TMPDIR/slow.py"
    DEVAGENT_DEVDOC_MERGE_SECS=1 DEVAGENT_DEVDOC_MERGE="$BATS_TEST_TMPDIR/slow.py" _refuses conflict
    [[ "$SYNC_LINE" == *"conflicts in proj/WBS.md: the entry merge failed (timed out after 1 s)."* ]]
    # A timeout is transient: the remedy is the next close's retry, not a hand merge first.
    [[ "$SYNC_LINE" == *"The next close tries the merge by entry again; if it times out again, merge origin/main into main by hand"* ]]
    [[ "$SYNC_LINE" != *"Merge origin/main into main by hand"* ]]
}

@test "#1365 sync: a clean-mode merger past its time bound keeps git's result and warns" {
    sync_other proj/WBS.md "$(_wmv last)" 'A: move Leaf one'
    sync_commit "$SYNC_B" proj/WBS.md "$(_wmv first)" 'B: move Leaf one'
    printf 'import time\ntime.sleep(60)\n' > "$BATS_TEST_TMPDIR/slow.py"
    DEVAGENT_DEVDOC_MERGE_SECS=1 DEVAGENT_DEVDOC_MERGE="$BATS_TEST_TMPDIR/slow.py" sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_OUTCOME" = merged ]
    [ "$SYNC_RC" = 1 ]
    [ "$SYNC_REASON" = entry-merge ]
    [[ "$SYNC_LINE" == *": the entry merge of proj/WBS.md failed (timed out after 1 s), so git's own merge was kept. "* ]]
    [[ "$SYNC_LINE" == *"the next merge tries by entry again"* ]]
    [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" ]
    [ "$(git -C "$SYNC_B" rev-parse 'HEAD^{tree}')" = "$(_gittree)" ]
    [ -z "$(_body)" ]
}

@test "#1365 sync: merger failure refuses with its exit code and changes nothing" {
    _two_priorities
    printf 'import sys\nsys.exit(5)\n' > "$BATS_TEST_TMPDIR/stub.py"
    DEVAGENT_DEVDOC_MERGE="$BATS_TEST_TMPDIR/stub.py" _refuses conflict
    [[ "$SYNC_LINE" == *"conflicts in proj/WBS.md: the entry merge failed (exit 5)."* ]]
    [[ "$SYNC_LINE" == *"by hand"* ]]
}

@test "#1365 sync: criss-cross histories are not merged by entry" {
    # x and y merged both ways round: the two tips have two merge bases.
    sync_commit "$SYNC_B" x.txt x 'x'; x="$(git -C "$SYNC_B" rev-parse HEAD)"
    git -C "$SYNC_B" reset -q --hard HEAD~1
    sync_commit "$SYNC_B" y.txt y 'y'; y="$(git -C "$SYNC_B" rev-parse HEAD)"
    git -C "$SYNC_B" reset -q --hard "$x"
    git -C "$SYNC_B" merge -q --no-ff -m 'xy' "$y"
    sync_commit "$SYNC_B" proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P2}')" 'one side: P2'
    git -C "$SYNC_B" push -q origin HEAD:main 2>/dev/null
    git -C "$SYNC_B" reset -q --hard "$y"
    git -C "$SYNC_B" merge -q --no-ff -m 'yx' "$x"
    sync_commit "$SYNC_B" proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P1}')" 'other side: P1'
    [ "$(git -C "$SYNC_B" merge-base --all HEAD origin/main | wc -l)" -eq 2 ]
    _refuses conflict
    [[ "$SYNC_LINE" == *"merging origin/main conflicts in proj/WBS.md. "* ]]
}

@test "#1365 sync: a conflicted path the merge would not rewrite refuses as today (rename on one side)" {
    _seed old/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w}')"
    sync_other old/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P2}')" 'A: P2 in old/'
    git -C "$SYNC_B" mv old new
    _w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P1}' > "$SYNC_B/new/WBS.md"
    git -C "$SYNC_B" add -A; git -C "$SYNC_B" commit -q -m 'B: old/ to new/, P1'
    _refuses conflict
    [[ "$SYNC_LINE" == *"merging origin/main conflicts in new/WBS.md. "* ]]
}

@test "#1365 sync: a failed ls-tree is git-failed, never an absent side" {
    _two_priorities
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" fail:ls-tree:2)"
    _refuses git-failed
    [[ "$SYNC_LINE" == *"git ls-tree exited 2: fatal: synthetic ls-tree failure"* ]]
}

@test "#1365 sync: clean git merge with a row moved on both sides is merged by entry" {
    sync_other proj/WBS.md "$(_wmv last)" 'A: move Leaf one'
    sync_commit "$SYNC_B" proj/WBS.md "$(_wmv first)" 'B: move Leaf one'
    sync_run "$SYNC_B_DOC" Issue-7 30
    _merged_ok
    [ -z "$SYNC_LINE" ]
    [ "$(_count "$(_three proj/WBS.md)" 'issue: Issue-1')" = 1 ]
    [ "$(_three proj/WBS.md)" = "$(_wmv first)" ]
    [ "$(_body)" = 'Merged by entry: proj/WBS.md' ]
    # git's own merge holds the row twice
    [ "$(_count "$(git -C "$SYNC_B" show "$(_gittree):proj/WBS.md")" 'issue: Issue-1')" = 2 ]
}

@test "#1365 sync: clean git merge the entry merge would refuse keeps git's result" {
    sync_other proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w}' '  - [ ] Again {issue: Issue-1, est: 1d}')" 'A: Issue-1 twice'
    sync_commit "$SYNC_B" proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 2w}')" 'B: estimate'
    sync_run "$SYNC_B_DOC" Issue-7 30
    _merged_ok
    [ -z "$SYNC_LINE" ]
    [ "$(git -C "$SYNC_B" rev-parse 'HEAD^{tree}')" = "$(_gittree)" ]
    [ -z "$(_body)" ]
    # one info line names the file and the refusal
    grep -qF "the entry merge of proj/WBS.md refused (Issue-1 is on two rows on origin/main), so git's own merge of it was kept." "$SYNC_ERR" \
        || { cat "$SYNC_ERR" >&2; false; }
}

@test "#1365 sync: both sides reorder one parent's rows with a clean git merge: git's result is kept" {
    _r12() {   # _r12 <n>…: Epic A with rows R<n> in that order
        printf '%s\n' '# proj WBS' '- [ ] Epic A'
        local n
        for n in "$@"; do printf '  - [ ] R%s {issue: Issue-%s, est: 1w}\n' "$n" "$n"; done
    }
    _seed proj/WBS.md "$(_r12 1 2 3 4 5 6 7 8 9 10 11 12)"
    sync_other proj/WBS.md "$(_r12 1 2 3 4 5 6 7 8 9 12 10 11)" 'A: move R12 up'
    sync_commit "$SYNC_B" proj/WBS.md "$(_r12 2 3 1 4 5 6 7 8 9 10 11 12)" 'B: move R1 down'
    sync_run "$SYNC_B_DOC" Issue-7 30
    _merged_ok
    [ -z "$SYNC_LINE" ]
    # git's bytes, both moves kept; nothing merged by entry
    [ "$(git -C "$SYNC_B" rev-parse 'HEAD^{tree}')" = "$(_gittree)" ]
    [ "$(_three proj/WBS.md)" = "$(_r12 2 3 1 4 5 6 7 8 9 12 10 11)" ]
    [ -z "$(_body)" ]
}

@test "#1365 sync: both sides reorder one parent's rows and git conflicts: both moves and the edit are kept" {
    _r12() {   # _r12 <n>…: Epic A with rows R<n> in that order; 12p is R12 with a priority
        printf '%s\n' '# proj WBS' '- [ ] Epic A'
        local n e
        for n in "$@"; do
            e=''; [ "$n" != 12p ] || { n=12; e=', priority: P1'; }
            printf '  - [ ] R%s {issue: Issue-%s, est: 1w%s}\n' "$n" "$n" "$e"
        done
    }
    _seed proj/WBS.md "$(_r12 1 2 3 4 5 6 7 8 9 10 11 12)"
    sync_other proj/WBS.md "$(_r12 1 2 3 4 5 6 7 8 9 12 10 11)" 'A: move R12 up'
    sync_commit "$SYNC_B" proj/WBS.md "$(_r12 2 3 1 4 5 6 7 8 9 10 11 12p)" 'B: move R1 down, R12 priority'
    # git alone conflicts, so the entry merge runs in conflicted mode
    git -C "$SYNC_B" fetch -q origin
    run git -C "$SYNC_B" merge-tree --write-tree HEAD origin/main
    [ "$status" -eq 1 ]
    sync_run "$SYNC_B_DOC" Issue-7 30
    _merged_ok
    [ -z "$SYNC_LINE" ]
    [ "$(_three proj/WBS.md)" = "$(_r12 2 3 1 4 5 6 7 8 9 12p 10 11)" ]
    [ "$(_body)" = 'Merged by entry: proj/WBS.md' ]
}

@test "#1365 sync: a folder renamed on this side is left to git (no stray file)" {
    _seed other/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w}')"
    sync_other other/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w}' '- [ ] Epic N {issue: Issue-9}')" 'A: a row in other/'
    git -C "$SYNC_B" mv other other2
    git -C "$SYNC_B" commit -q -m 'B: other/ to other2/'
    sync_run "$SYNC_B_DOC" Issue-7 30
    _merged_ok
    [ "$(git -C "$SYNC_B" rev-parse 'HEAD^{tree}')" = "$(_gittree)" ]
    [ -z "$(git -C "$SYNC_B" ls-tree --name-only HEAD -- other/WBS.md)" ]
    [ ! -e "$SYNC_B/other/WBS.md" ]
    [ "$(_count "$(_three other2/WBS.md)" 'issue: Issue-9')" = 1 ]
    [ -z "$(_body)" ]
}

@test "#1365 sync: clean-mode merger crash keeps git's result and warns naming the file" {
    sync_other proj/WBS.md "$(_wmv last)" 'A: move Leaf one'
    sync_commit "$SYNC_B" proj/WBS.md "$(_wmv first)" 'B: move Leaf one'
    printf 'raise RuntimeError("boom")\n' > "$BATS_TEST_TMPDIR/crash.py"
    DEVAGENT_DEVDOC_MERGE="$BATS_TEST_TMPDIR/crash.py" sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_OUTCOME" = merged ]
    [ "$SYNC_RC" = 1 ]
    [ "$SYNC_REASON" = entry-merge ]
    [[ "$SYNC_LINE" == "devDoc sync finished for "*": the entry merge of proj/WBS.md failed (exit 1: RuntimeError: boom), so git's own merge was kept. "* ]]
    [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" ]
    [ "$(git -C "$SYNC_B" rev-parse 'HEAD^{tree}')" = "$(_gittree)" ]
    [ -z "$(_body)" ]
    # a failed git call in clean mode does the same
    sync_fixture "$R/g"
    _seed proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w}')"
    sync_other proj/WBS.md "$(_wmv last)" 'A: move Leaf one'
    sync_commit "$SYNC_B" proj/WBS.md "$(_wmv first)" 'B: move Leaf one'
    DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" fail:ls-tree:2)" sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_OUTCOME" = merged ]
    [ "$SYNC_REASON" = entry-merge ]
    [[ "$SYNC_LINE" == *": the entry merge of proj/WBS.md failed (git ls-tree exited 2), so git's own merge was kept. "* ]]
    [ "$(git -C "$SYNC_B" rev-parse 'HEAD^{tree}')" = "$(_gittree)" ]
}

@test "#1365 sync: conflicted mode keeps git's result for a cleanly merged file whose entry merge refuses" {
    _pconfig
    _register_conflict templates/potholes.md 'proj Issue'
    sync_other proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w}' '  - [ ] Again {issue: Issue-1, est: 1d}')" 'A: Issue-1 twice'
    sync_commit "$SYNC_B" proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 2w}')" 'B: estimate'
    _prun
    _merged_ok
    [ "$(_body)" = 'Merged by entry: templates/potholes.md' ]
    [ "$(git -C "$SYNC_B" rev-parse HEAD:proj/WBS.md)" = "$(git -C "$SYNC_B" rev-parse "$(_gittree):proj/WBS.md")" ]
    grep -qF "the entry merge of proj/WBS.md refused (Issue-1 is on two rows on origin/main), so git's own merge of it was kept." "$BATS_TEST_TMPDIR/prun.err" \
        || { cat "$BATS_TEST_TMPDIR/prun.err" >&2; false; }
}

@test "#1365 sync: a merged register that adds a violation refuses (multiset, real check)" {
    _pconfig
    # The base already holds an entry with no citation, so every side has that reason;
    # a stub merger writes ours plus a second such line: the count grows.
    _seed templates/potholes.md "$(_reg 'proj Issue' '- no citation here')"
    sync_other templates/potholes.md "$(_reg 'proj Issue' '- no citation here' '- from A (proj Issue-8).')" 'A: register'
    sync_commit "$SYNC_B" templates/potholes.md "$(_reg 'proj Issue' '- no citation here' '- from B (proj Issue-9).')" 'B: register'
    printf '%s\n' 'import os, sys' 'd = os.path.dirname(sys.argv[1])' \
        'for line in open(sys.argv[1], "rb").read().decode().splitlines():' \
        '    kind, path, b, o, t, out = line.split("\t")' \
        '    data = open(os.path.join(d, o), "rb").read()' \
        '    open(os.path.join(d, out), "wb").write(data + b"- a second line with no citation\n")' \
        > "$BATS_TEST_TMPDIR/addbad.py"
    before="$(sync_snapshot "$SYNC_B")"
    DEVAGENT_DEVDOC_MERGE="$BATS_TEST_TMPDIR/addbad.py" _prun
    [ "$SYNC_REASON" = conflict ] || { echo "$SYNC_OUTCOME $SYNC_REASON: $SYNC_LINE" >&2; false; }
    [[ "$SYNC_LINE" == *"conflicts in templates/potholes.md: the merged register would add the violation: bullet does not end in the citation grammar"* ]]
    [[ "$SYNC_LINE" == *"by hand"* ]]
    [ "$(sync_snapshot "$SYNC_B")" = "$before" ]
}

# _argv_wrapper <dir> <lock path> — this file's DEVAGENT_GIT stand-in: each call
# appends "<held|free> <argv…>" to <dir>/argv (held: the devDoc lock dir exists at
# the call), then runs the real git.
_argv_wrapper() {
    mkdir -p "$1"
    {
        printf '#!%s\n' "$BASH"
        printf 'lock=%q; log=%q; real=%q\n' "$2" "$1/argv" "$(command -v git)"
        printf '%s\n' 'if [ -e "$lock" ]; then h=held; else h=free; fi' \
            'printf "%s %s\n" "$h" "$*" >> "$log"' 'exec "$real" "$@"'
    } > "$1/git"
    chmod +x "$1/git"
    printf '%s\n' "$1/git"
}

@test "#1365 sync: merge runs in one hold" {
    sync_other proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w, priority: P1}')" 'A: priority'
    sync_commit "$SYNC_B" proj/WBS.md "$(_w '  - [x] Leaf one {issue: Issue-1, est: 1w, status_src: tracker}')" 'B: done'
    d="$BATS_TEST_TMPDIR/av"
    DEVAGENT_GIT="$(_argv_wrapper "$d" "$(devdoc_lock_test_path "$SYNC_B_DOC")")" sync_run "$SYNC_B_DOC" Issue-7 30
    _merged_ok
    [ "$(_body)" = 'Merged by entry: proj/WBS.md' ]
    a="$(grep -n -m1 ' merge-tree ' "$d/argv" | cut -d: -f1)"
    z="$(grep -n -m1 ' merge --ff-only' "$d/argv" | cut -d: -f1)"
    [ -n "$a" ] && [ -n "$z" ] && [ "$a" -lt "$z" ]
    span="$(sed -n "${a},${z}p" "$d/argv")"
    for c in 'merge-base --all' 'diff --name-only --no-renames -z' 'ls-tree -z' 'cat-file blob' \
             'hash-object -w --no-filters --stdin' 'read-tree' 'update-index -z --index-info' 'write-tree' 'commit-tree'; do
        [ "$(_count "$span" " $c")" -ge 1 ] || { echo "no '$c' call in the hold:" >&2; echo "$span" >&2; false; }
    done
    for c in 'merge-base --all' 'ls-tree -z' 'hash-object' 'read-tree' 'update-index' 'write-tree'; do
        [ "$(_count "$(cat "$d/argv")" " $c")" = "$(_count "$span" " $c")" ] || { echo "'$c' outside the hold" >&2; false; }
    done
    [ -z "$(grep -v '^held ' <<<"$span")" ] || { echo "a call in the span ran unheld:" >&2; echo "$span" >&2; false; }
    [ -z "$(grep -E ' (ls-remote|fetch|push)( |$)' <<<"$span")" ]
}

@test "#1365 sync: step 21 clean merge with a row moved on both sides is merged by entry" {
    sync_other proj/WBS.md "$(_wmv last)" 'A: move Leaf one'
    a="$(git -C "$SYNC_A" rev-parse HEAD)"
    sync_commit "$SYNC_B" proj/WBS.md "$(_wmv first)" 'B: move Leaf one'
    sync_run "$SYNC_B_DOC" Issue-7 30 no-push
    [ "$SYNC_OUTCOME" = merged ] || { echo "$SYNC_OUTCOME $SYNC_REASON: $SYNC_LINE" >&2; false; }
    [ "$SYNC_RC" = 0 ]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$a" ]
    [ "$(git -C "$SYNC_B" rev-parse HEAD^2)" = "$a" ]
    [ "$(git -C "$SYNC_B" show HEAD:proj/WBS.md)" = "$(_wmv first)" ]
    [ "$(cat "$SYNC_B/proj/WBS.md")" = "$(_wmv first)" ]
    [ "$(_body)" = 'Merged by entry: proj/WBS.md' ]
    [ "$(git -C "$SYNC_B" log -1 --format=%s)" = 'devdoc: merge origin/main into main (Issue-7 wbs update)' ]
}

@test "#1365 sync: step 21 clean merge the entry merge would refuse keeps git's result" {
    sync_other proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 1w}' '  - [ ] Again {issue: Issue-1, est: 1d}')" 'A: Issue-1 twice'
    a="$(git -C "$SYNC_A" rev-parse HEAD)"
    sync_commit "$SYNC_B" proj/WBS.md "$(_w '  - [ ] Leaf one {issue: Issue-1, est: 2w}')" 'B: estimate'
    sync_run "$SYNC_B_DOC" Issue-7 30 no-push
    [ "$SYNC_OUTCOME" = merged ]
    [ "$SYNC_RC" = 0 ]
    [ -z "$SYNC_LINE" ]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$a" ]
    [ "$(git -C "$SYNC_B" rev-parse 'HEAD^{tree}')" = "$(_gittree)" ]
    [ -z "$(_body)" ]
}

@test "#1365 merger: blob paths resolve against the manifest's directory (mktemp -d)" {
    # Git Bash: the manifest's own path is MSYS (argv, converted for python3); its
    # contents name blobs relative to it, so no MSYS path is read from a file.
    local d cite m="$DEVAGENT_ROOT/scripts/lib/devdoc-merge.py"
    cite="$(. "$DEVAGENT_ROOT/scripts/lib/potholes.sh" && printf '%s' "$POTHOLES_CITE_TAIL_RE")"
    d="$(mktemp -d)"
    printf '%s\n' '- [ ] T {issue: Issue-1}' > "$d/base"
    printf '%s\n' '- [ ] T {issue: Issue-1, priority: P1}' > "$d/ours"
    printf '%s\n' '- [x] T {issue: Issue-1}' > "$d/theirs"
    printf 'wbs\tproj/WBS.md\tbase\tours\ttheirs\tmerged\n' > "$d/manifest"
    cd "$BATS_TEST_TMPDIR"
    run python3 -I -X utf8 "$m" "$d/manifest" origin/main "$cite"
    [ "$status" -eq 0 ] || { echo "$output"; rm -rf "$d"; false; }
    [ "$(cat "$d/merged")" = '- [x] T {issue: Issue-1, priority: P1}' ] || { cat "$d/merged"; rm -rf "$d"; false; }
    [ ! -e "$BATS_TEST_TMPDIR/merged" ]
    rm -rf "$d"
}

# #1365 docs (Task 6). Each home is read flat (lowercase, whitespace runs as one
# space), so a claim is pinned, not its line wrapping or one wording (Issue-561).
_flat_doc() { tr '[:upper:]' '[:lower:]' | tr -s ' \t\r\n' '    '; }
_doc_has() {   # _doc_has <home> <text> <ERE>… — every ERE matches <text>
    local home="$1" text="$2" re; shift 2
    for re in "$@"; do
        grep -qE -- "$re" <<<"$text" || { echo "$home does not say: $re" >&2; return 1; }
    done
}

@test "#1365 docs: cleanup.md and the spec say what is merged by entry and what is refused" {
    local R0="$BATS_TEST_DIRNAME/.." spec cl tree para sec req cmt
    spec="$R0/docs/specs/2026-05-19-devagent-plugin-design.md"
    cl="$R0/commands/cleanup.md"
    # The claims both prose homes make.
    local claims=('merged by entry' '#1365' 'names? the file, the entry,? and the key'
        'wbs\.md' 'wbs-ownership\.jsonl' 'potholes\.md'
        'glyph.{1,16}status_src.{1,16}mr' 'tracker.{1,12}checklist.{1,12}mr.{1,12}absent'
        "keeps? git.s (own )?(result|merge|tree)|git.s (own )?(result|merge|tree) (is )?kept"
        'merged by entry: ' 'step 21' 'entry-merge'
        "both sides.{0,2} moves are kept" 'next close, which tries the merge by entry again')
    # The spec's layout tree: the merger next to merge-forward-hunks.py, and the sync's line.
    tree="$(grep -E '^│.*#   (devdoc-merge\.py|devdoc-repo\.sh) ' "$spec" | _flat_doc)"
    _doc_has 'spec layout tree' "$tree" 'devdoc-merge\.py — #1365 .*by entry' 'devdoc-repo\.sh — .*#1365'
    [ "$(grep -A1 -E '#   merge-forward-hunks\.py ' "$spec" | grep -c 'devdoc-merge\.py')" -eq 1 ]
    # §3.3: from the devDoc sync bullet to the per-step commits bullet.
    para="$(awk '/^- \*\*devDoc sync \(#1148\)\.\*\*/{f=1} f && /^- \*\*Per-step commits/{exit} f' "$spec" | _flat_doc)"
    [ -n "$para" ]
    _doc_has 'spec §3.3' "$para" "${claims[@]}"
    # cleanup.md: the whole '## The devDoc sync (#1148)' section.
    sec="$(awk '/^## The devDoc sync \(#1148\)/{f=1; next} f && /^## /{exit} f' "$cl" | _flat_doc)"
    [ -n "$sec" ]
    _doc_has 'cleanup.md' "$sec" "${claims[@]}"
    _doc_has 'cleanup.md diverged row' "$(grep -E '^\| diverged \|' "$cl" | _flat_doc)" 'by entry' '#1365'
    # requirements.md: the cleanup FR's sync sentence.
    req="$(_flat_doc < "$R0/docs/requirements.md")"
    _doc_has 'requirements.md' "$req" '#1148\)[^.]*by entry[^.]*\(#1365\)'
    # The return channel's reasons, and the changelog entry.
    cmt="$(awk '/^# devdoc_sync <devdoc_dir>/{f=1} f && /^devdoc_sync\(\)/{exit} f' "$R0/scripts/lib/devdoc-repo.sh" | _flat_doc)"
    _doc_has 'devdoc_sync comment' "$cmt" 'devdoc_sync_reason .*entry-merge'
    # The entry moves into CHANGELOG.md at a release (#1127): read it through the helper.
    . "$R0/tests/lib/changelog-text.bash"
    [ "$(changelog_text "$R0" | grep -cE '^- \*\*Changed: .*\(#1365\)\.\*\*')" -eq 1 ]
}
