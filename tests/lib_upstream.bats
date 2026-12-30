#!/usr/bin/env bats
# Unit tests for scripts/lib/upstream.sh — behind-upstream detection (#26).
# Real local git repos, no network.
load 'helpers/common'

setup() {
    devagent_test_setup
    REPO="$DEVAGENT_TMP/up"; mkdir -p "$REPO"
    ( cd "$REPO" && git -c init.defaultBranch=main init -q \
      && git config user.email t@e && git config user.name T \
      && echo base > f && git add f && git commit -q -m base )
    . "$DEVAGENT_ROOT/scripts/lib/upstream.sh"
}
teardown() { devagent_test_teardown; }

@test "upstream_behind_count: 0 when base == upstream" {
    ( cd "$REPO" && git branch up )
    run upstream_behind_count "$REPO" main up
    [ "$status" -eq 0 ]; [ "$output" = "0" ]
}

@test "upstream_behind_count: N when base is behind" {
    ( cd "$REPO" && git branch base && echo a >> f && git commit -qam a \
      && echo b >> f && git commit -qam b && git branch up )
    run upstream_behind_count "$REPO" base up
    [ "$output" = "2" ]
}

@test "upstream_behind_count: empty when a ref is missing" {
    run upstream_behind_count "$REPO" main no-such-ref
    [ "$status" -eq 0 ]; [ -z "$output" ]
}

@test "is_fast_forward: true when from is an ancestor of to" {
    ( cd "$REPO" && git branch from && echo a >> f && git commit -qam a && git branch to )
    run is_fast_forward "$REPO" from to
    [ "$status" -eq 0 ]   # from (C0) is an ancestor of to (C1) → FF possible
}

@test "is_fast_forward: false when from has diverged from to" {
    ( cd "$REPO" && git checkout -q -b from && echo F > g && git add g && git commit -qam from \
      && git checkout -q -b to main && echo T > h && git add h && git commit -qam to )
    run is_fast_forward "$REPO" from to
    [ "$status" -ne 0 ]   # divergent → not a fast-forward
}

@test "is_fast_forward: false (fail safe) when a ref is missing" {
    run is_fast_forward "$REPO" main no-such-ref
    [ "$status" -ne 0 ]
}

@test "branch_conflicts_upstream: false when branch merges cleanly" {
    ( cd "$REPO" && git checkout -q -b feat && echo x > g && git add g && git commit -qam g \
      && git checkout -q main && echo y > h && git add h && git commit -qam h )
    run branch_conflicts_upstream "$REPO" feat main
    [ "$status" -ne 0 ]   # non-zero = no conflict
}

@test "branch_conflicts_upstream: true when both edit the same line" {
    ( cd "$REPO" && git checkout -q -b feat && echo FEAT > f && git commit -qam f \
      && git checkout -q main && echo MAIN > f && git commit -qam m )
    run branch_conflicts_upstream "$REPO" feat main
    [ "$status" -eq 0 ]   # zero = conflict detected
}

@test "upstream_fetch: silent no-op (exit 0, no warning) when remote not configured" {
    run upstream_fetch "$REPO" no-such-remote
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "branch_conflicts_upstream: fail-safe (no conflict) when merge-tree is unsupported" {
    # Simulate git < 2.38: merge-tree exits 129 (unknown --write-tree flag). The
    # helper must NOT report a (false) conflict — a real same-line conflict here
    # would hard-stop ship if mis-detected.
    local fakegit="$DEVAGENT_TMP/fakegit"
    cat > "$fakegit" <<EOF
#!/usr/bin/env bash
case " \$* " in
  *" merge-tree "*) exit 129 ;;
  *) exec git "\$@" ;;
esac
EOF
    chmod +x "$fakegit"
    ( cd "$REPO" && git checkout -q -b feat && echo FEAT > f && git commit -qam f \
      && git checkout -q main && echo MAIN > f && git commit -qam m )
    DEVAGENT_GIT="$fakegit" run branch_conflicts_upstream "$REPO" feat main
    [ "$status" -ne 0 ]   # fail-safe: no conflict reported, no hard-stop
}

@test "upstream_fetch: UPSTREAM_FETCH_STATUS records skipped / ok / failed (#590)" {
    # No remote configured → skipped (the silent no-op branch).
    upstream_fetch "$REPO" origin
    [ "$UPSTREAM_FETCH_STATUS" = "skipped" ]
    # Empty remote name → skipped.
    upstream_fetch "$REPO" ""
    [ "$UPSTREAM_FETCH_STATUS" = "skipped" ]
    # A reachable local bare remote → ok.
    git init -q --bare "$DEVAGENT_TMP/bare.git"
    ( cd "$REPO" && git remote add origin "$DEVAGENT_TMP/bare.git" && git push -q origin main )
    upstream_fetch "$REPO" origin
    [ "$UPSTREAM_FETCH_STATUS" = "ok" ]
    # Configured but unreachable → failed; the call still returns 0 (bats would
    # fail this test on a non-zero return, so the line below IS the rc assert).
    ( cd "$REPO" && git remote set-url origin "$DEVAGENT_TMP/does-not-exist.git" )
    upstream_fetch "$REPO" origin 2>/dev/null
    [ "$UPSTREAM_FETCH_STATUS" = "failed" ]
}

@test "upstream_fetch: the fetch runs with GIT_TERMINAL_PROMPT=0 — a credential prompt fails, never hangs (#590)" {
    # A recording git shim: answers every subcommand with rc 0 and logs the
    # prompt guard it saw on the fetch call.
    printf '%s\n' '#!/usr/bin/env bash' \
      'case " $* " in *" fetch "*) echo "prompt=${GIT_TERMINAL_PROMPT:-unset}" >> "$DEVAGENT_STUB_LOG" ;; esac' \
      'exit 0' > "$DEVAGENT_STUB_BIN/git-rec"
    chmod +x "$DEVAGENT_STUB_BIN/git-rec"
    DEVAGENT_GIT="$DEVAGENT_STUB_BIN/git-rec" upstream_fetch "$REPO" origin
    [ "$UPSTREAM_FETCH_STATUS" = "ok" ]
    devagent_assert_logged "prompt=0"
}

# ---- #660: upstream_branch_tip, the bounded FRESHNESS question -----------------------
# Origins are LOCAL bare repos under $DEVAGENT_TMP: no network, no DNS.
_origin660() {
    git -c init.defaultBranch=main init -q --bare "$DEVAGENT_TMP/o660.git"
    git -C "$REPO" remote add origin "$DEVAGENT_TMP/o660.git"
    git -C "$REPO" push -q origin main
}
# Move origin's <branch> (default main) one commit past its tip, inside the bare repo (no
# second clone). The new object exists only at origin. Prints the new tip.
_move660() {
    local b="${1:-main}" o="$DEVAGENT_TMP/o660.git" p new
    p="$(git -C "$o" rev-parse -q --verify "refs/heads/$b" || git -C "$o" rev-parse refs/heads/main)"
    new="$(git -C "$o" -c user.email=m@e -c user.name=M commit-tree "$p^{tree}" -p "$p" -m "origin moves $b")"
    git -C "$o" update-ref "refs/heads/$b" "$new"
    printf '%s\n' "$new"
}
_hang660() {   # a git whose network calls hang; `exec` so timeout(1) kills the sleeper itself
    printf '%s\n' '#!/usr/bin/env bash' 'case " $* " in *" fetch "*|*" ls-remote "*) exec sleep 30 ;; esac' 'exec git "$@"' \
        > "$DEVAGENT_TMP/hang-git"
    chmod +x "$DEVAGENT_TMP/hang-git"
}
_argv660() {   # a git that records its argv ELEMENT-delimited (register Issue-593), then runs
    printf '%s\n' '#!/usr/bin/env bash' 'printf "[%s]" "$@" >> "$DEVAGENT_STUB_LOG"; echo >> "$DEVAGENT_STUB_LOG"' 'exec git "$@"' \
        > "$DEVAGENT_STUB_BIN/git-argv660"
    chmod +x "$DEVAGENT_STUB_BIN/git-argv660"
}

@test "#660 upstream_branch_tip and upstream_remote_configured exist (a 127 must not satisfy the legs below)" {
    type upstream_branch_tip
    type upstream_remote_configured
}

@test "#660 upstream_branch_tip: no origin gives (no-origin) and fetches nothing" {
    _argv660
    DEVAGENT_GIT="$DEVAGENT_STUB_BIN/git-argv660" upstream_branch_tip "$REPO" main 5
    [ "$UPSTREAM_TIP" = "(no-origin)" ]
    devagent_assert_logged "[remote][get-url][origin]"     # the recording git WAS used (non-vacuous)
    devagent_refute_logged "[fetch]"
    devagent_refute_logged "[ls-remote]"
    [ -z "$UPSTREAM_TIP_WHY" ]                               # no remotes at all: nothing to name
}

@test "#660 upstream_branch_tip: remotes present but none named origin give (no-origin) and name them" {
    # Step-15 review (Important 1): `git clone -o upstream`, or a renamed remote, must not
    # read as the silent single-tree case.
    git -C "$REPO" remote add upstream "$DEVAGENT_TMP/elsewhere.git"
    upstream_branch_tip "$REPO" main 5
    [ "$UPSTREAM_TIP" = "(no-origin)" ]
    [[ "$UPSTREAM_TIP_WHY" == *"no remote is named origin"* ]]
    [[ "$UPSTREAM_TIP_WHY" == *"upstream"* ]]
}

@test "#660 upstream_branch_tip: up to date and ahead both give origin's tip, not HEAD" {
    _origin660
    local tip; tip="$(git -C "$REPO" rev-parse HEAD)"
    upstream_branch_tip "$REPO" main 5
    [ "$UPSTREAM_TIP" = "$tip" ]
    ( cd "$REPO" && echo a >> f && git commit -qam ahead )
    [ "$(git -C "$REPO" rev-parse HEAD)" != "$tip" ]       # discriminating: HEAD moved past origin
    upstream_branch_tip "$REPO" main 5
    [ "$UPSTREAM_TIP" = "$tip" ]
}

@test "#660 upstream_branch_tip: a branch origin lacks gives (unpushed)" {
    _origin660
    git -C "$REPO" checkout -q -b feat/x
    upstream_branch_tip "$REPO" feat/x 5
    [ "$UPSTREAM_TIP" = "(unpushed)" ]
}

@test "#660 upstream_branch_tip: a tracking ref for a branch deleted at origin gives (unpushed), not its stale sha" {
    _origin660
    git -C "$REPO" update-ref refs/remotes/origin/gone HEAD             # a tracking ref for a branch origin lacks
    upstream_branch_tip "$REPO" gone 5
    [ "$UPSTREAM_TIP" = "(unpushed)" ]
}

@test "#660 upstream_branch_tip: a narrowed fetch refspec cannot leave a stale tip, and the config is untouched" {
    _origin660
    git -C "$REPO" push -q origin main:feat
    git -C "$REPO" fetch -q origin                                   # refs/remotes/origin/feat now exists
    git -C "$REPO" config remote.origin.fetch '+refs/heads/main:refs/remotes/origin/main'
    local tip; tip="$(_move660 feat)"
    upstream_branch_tip "$REPO" feat 5
    [ "$UPSTREAM_TIP" = "$tip" ]
    # HEAD (main) lacks the tip, so the one branch was fetched: the printed remedy's
    # origin/feat is current, where the configured narrowed refspec leaves the OLD sha.
    [ "$(git -C "$REPO" rev-parse refs/remotes/origin/feat)" = "$tip" ]
    [ "$(git -C "$REPO" config --get-all remote.origin.fetch)" = '+refs/heads/main:refs/remotes/origin/main' ]
}

@test "#660 upstream_branch_tip: an origin that cannot be reached gives (unreachable) naming git's exit" {
    git -C "$REPO" remote add origin "$DEVAGENT_TMP/no-such.git"
    upstream_branch_tip "$REPO" main 5
    [ "$UPSTREAM_TIP" = "(unreachable)" ]
    [[ "$UPSTREAM_TIP_WHY" == "git ls-remote exited "* ]]
    [[ "$UPSTREAM_TIP_WHY" == *"does not appear to be a git repository"* ]]      # #843: git's own text
}

@test "#660 upstream_branch_tip: a hung fetch is cut off at the bound and reported as timed out" {
    _origin660
    _hang660
    local t0=$SECONDS
    DEVAGENT_GIT="$DEVAGENT_TMP/hang-git" upstream_branch_tip "$REPO" main 1
    [ "$UPSTREAM_TIP" = "(unreachable)" ]
    [ "$UPSTREAM_TIP_WHY" = "timed out after 1s" ]
    [ $((SECONDS - t0)) -lt 15 ]                                     # the shim would hang 30 s
}

@test "#660 upstream_branch_tip: an origin with no timeout(1) on PATH returns 3 and never fetches unbounded" {
    _origin660
    local g rc=0
    g="$(command -v git)"
    mkdir -p "$DEVAGENT_TMP/emptybin"
    PATH="$DEVAGENT_TMP/emptybin" DEVAGENT_GIT="$g" upstream_branch_tip "$REPO" main 5 || rc=$?
    [ "$rc" -eq 3 ]
    [ -z "$UPSTREAM_TIP" ]
}

@test "#660 upstream_branch_tip: origin is asked with ONE bounded ls-remote; a fetch runs only when HEAD lacks the tip, and is narrow" {
    _origin660
    _argv660
    DEVAGENT_GIT="$DEVAGENT_STUB_BIN/git-argv660" upstream_branch_tip "$REPO" main 7
    [ "$UPSTREAM_TIP" = "$(git -C "$REPO" rev-parse HEAD)" ]
    devagent_assert_logged "[-C][$REPO][ls-remote][--exit-code][origin][refs/heads/main]"
    devagent_refute_logged "[fetch]"                                 # up to date: nothing fetched
    : > "$DEVAGENT_STUB_LOG"
    local tip; tip="$(_move660)"
    DEVAGENT_GIT="$DEVAGENT_STUB_BIN/git-argv660" upstream_branch_tip "$REPO" main 7
    [ "$UPSTREAM_TIP" = "$tip" ]
    devagent_assert_logged "[-C][$REPO][fetch][--quiet][--no-write-fetch-head][origin][+refs/heads/main:refs/remotes/origin/main]"
    devagent_refute_logged "[--prune]"
}

@test "#660 upstream_branch_tip: the fetch touches only origin/<branch> - other origin refs survive, no FETCH_HEAD" {
    # Whole-branch review (Important 2, measured): a pruned all-heads fetch deleted a
    # refs/remotes/origin/pr/* ref another refspec wrote, dropped the user's own tracking
    # ref for a branch deleted at origin, and rewrote FETCH_HEAD, which a concurrent
    # `git pull` in a shared tree reads.
    _origin660
    git -C "$REPO" update-ref refs/remotes/origin/pr/7 HEAD             # a pull-request ref
    git -C "$REPO" update-ref refs/remotes/origin/gone HEAD             # kept after its branch went at origin
    rm -f "$REPO/.git/FETCH_HEAD"
    local tip; tip="$(_move660)"                                      # HEAD lacks the tip: the fetch path runs
    upstream_branch_tip "$REPO" main 5
    [ "$UPSTREAM_TIP" = "$tip" ]
    [ "$(git -C "$REPO" rev-parse refs/remotes/origin/main)" = "$tip" ]   # the fetch DID run (non-vacuous)
    git -C "$REPO" rev-parse -q --verify refs/remotes/origin/pr/7          # not pruned
    git -C "$REPO" rev-parse -q --verify refs/remotes/origin/gone          # the user's prune policy decides, not run-suite
    [ ! -e "$REPO/.git/FETCH_HEAD" ]
}

@test "#660 upstream_branch_tip: a tree that already contains origin's tip writes nothing, not even its lagging tracking ref" {
    _origin660
    local old tip; old="$(git -C "$REPO" rev-parse HEAD)"
    tip="$(_move660)"
    git -C "$REPO" fetch -q origin main                              # the object is here...
    git -C "$REPO" merge -q --ff-only FETCH_HEAD                      # ...and HEAD contains it
    git -C "$REPO" update-ref refs/remotes/origin/main "$old"        # the tracking ref lags, on purpose
    rm -f "$REPO/.git/FETCH_HEAD"
    upstream_branch_tip "$REPO" main 5
    [ "$UPSTREAM_TIP" = "$tip" ]
    [ "$(git -C "$REPO" rev-parse refs/remotes/origin/main)" = "$old" ]   # not written
    [ ! -e "$REPO/.git/FETCH_HEAD" ]
}

@test "#782 bounded_call cuts a hung command off at the bound and returns 124" {
    printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$DEVAGENT_TMP/hang782"
    chmod +x "$DEVAGENT_TMP/hang782"
    local t0=$SECONDS rc=0
    bounded_call 1 "$DEVAGENT_TMP/hang782" || rc=$?
    [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]
    [ $((SECONDS - t0)) -lt 8 ]                                      # the stub would hang 30 s
}

@test "#782 bounded_call passes stdout, stderr and rc through" {
    printf '#!/usr/bin/env bash\necho o\necho e >&2\nexit 3\n' > "$DEVAGENT_TMP/talk782"
    chmod +x "$DEVAGENT_TMP/talk782"
    local rc=0
    bounded_call 5 "$DEVAGENT_TMP/talk782" >"$DEVAGENT_TMP/o" 2>"$DEVAGENT_TMP/e" || rc=$?
    [ "$rc" -eq 3 ]
    [ "$(cat "$DEVAGENT_TMP/o")" = "o" ]
    [ "$(cat "$DEVAGENT_TMP/e")" = "e" ]
}

# ---- #1148: the budget primitives and upstream_branch_tip's deadline -------------------
@test "#1148 bounded_secs_left: decimal, refuses under 1 s" {
    local rc=0
    bounded_now_us
    bounded_secs_left $((BOUNDED_NOW_US + 2500000))
    if [ -n "${EPOCHREALTIME:-}" ]; then                             # the decimal limb needs bash 5
        [[ "$BOUNDED_SECS" =~ ^[0-9]+\.[0-9]{6}$ ]]
        awk -v s="$BOUNDED_SECS" 'BEGIN { exit !(s >= 1.9 && s <= 2.5) }'
    fi
    bounded_now_us
    bounded_secs_left $((BOUNDED_NOW_US + 500000)) || rc=$?
    [ "$rc" -eq 1 ]
    [ -z "$BOUNDED_SECS" ]
    bounded_now_us                                                   # <max_secs> caps it (a clock stepped back)
    bounded_secs_left $((BOUNDED_NOW_US + 90000000)) 3
    awk -v s="$BOUNDED_SECS" 'BEGIN { exit !(s == 3) }'
}

@test "#1148 bounded_now_us without EPOCHREALTIME: whole seconds, no fork" {
    run bash -c 'unset EPOCHREALTIME; . "$1"; bounded_now_us; echo "$BOUNDED_NOW_US"' _ "$DEVAGENT_ROOT/scripts/lib/upstream.sh"
    [ "$status" -eq 0 ]
    [[ "$output" =~ ^[0-9]{10,}000000$ ]]
    [ $(( ${output%000000} - $(date +%s) )) -le 1 ]
}

@test "#1148 upstream_branch_tip deadline bounds the fetch; both rcs set" {
    _origin660
    local tip tip2
    tip="$(_move660)"
    bounded_now_us                                                   # behind, 0.4 s left: no fetch starts
    upstream_branch_tip "$REPO" main 5 $((BOUNDED_NOW_US + 400000))
    [ "$UPSTREAM_TIP" = "$tip" ]
    [ "$UPSTREAM_ASK_RC" = 0 ]
    [ "$UPSTREAM_FETCH_RC" = budget ]
    [ "$(git -C "$REPO" rev-parse refs/remotes/origin/main)" != "$tip" ]
    bounded_now_us                                                   # 30 s left: the fetch runs
    upstream_branch_tip "$REPO" main 5 $((BOUNDED_NOW_US + 30000000))
    [ "$UPSTREAM_FETCH_RC" = 0 ]
    [ "$(git -C "$REPO" rev-parse refs/remotes/origin/main)" = "$tip" ]
    _hang660                                                         # the ask times out
    DEVAGENT_GIT="$DEVAGENT_TMP/hang-git" upstream_branch_tip "$REPO" main 1
    [ "$UPSTREAM_ASK_RC" = 124 ] || [ "$UPSTREAM_ASK_RC" = 137 ]
    [ -z "$UPSTREAM_FETCH_RC" ]
    tip2="$(_move660)"                                               # no deadline: the 3-arg call
    upstream_branch_tip "$REPO" main 5
    [ "$UPSTREAM_FETCH_RC" = 0 ]
    [ "$(git -C "$REPO" rev-parse refs/remotes/origin/main)" = "$tip2" ]
}

# ---- #843: the shared fetch helpers ----
@test "#843 fetch_timeout_resolve, git_err_line and net_capture exist (a 127 must not satisfy the legs below)" {
    type fetch_timeout_resolve
    type git_err_line
    type net_capture
}

@test "#843 fetch_timeout_resolve: default 30, a set value, and an empty value" {
    fetch_timeout_resolve
    [ "$FETCH_TIMEOUT_SECS" = 30 ]
    DEVAGENT_FETCH_TIMEOUT=7 fetch_timeout_resolve
    [ "$FETCH_TIMEOUT_SECS" = 7 ]
    DEVAGENT_FETCH_TIMEOUT="" fetch_timeout_resolve
    [ "$FETCH_TIMEOUT_SECS" = 30 ]
}

@test "#843 fetch_timeout_resolve dies on a bad value naming the knob" {
    type fetch_timeout_resolve
    local v
    for v in abc 0 -1 1.5 ' 5' '５'; do
        DEVAGENT_FETCH_TIMEOUT="$v" run fetch_timeout_resolve
        echo "row '$v': $status $output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"DEVAGENT_FETCH_TIMEOUT"* ]]
        [[ "$output" == *"got '$v'"* ]]
    done
}

@test "#843 git_err_line: one line, capped, no blank lines" {
    git_err_line $'ssh: connect to host h port 22: Connection refused\r\n\nfatal: Could not read from remote repository.\n'
    [[ "$GIT_ERR_LINE" == *"Connection refused | fatal: Could not read from remote repository."* ]]
    [[ "$GIT_ERR_LINE" != *$'\r'* ]]
    local usage; usage="$(printf 'error: unknown option `x'"'"'\n'; for ((i = 0; i < 60; i++)); do printf '    -%d, --option-%d   some usage text\n' "$i" "$i"; done)"
    git_err_line "$usage"
    [[ "$GIT_ERR_LINE" == *"unknown option"* ]]
    [[ "$GIT_ERR_LINE" != *$'\n'* ]]
    [ "${#GIT_ERR_LINE}" -le 363 ]
    git_err_line $' \n\t\n'
    [ -z "$GIT_ERR_LINE" ]
}

@test "#843 git_err_line keeps the verdict after a long banner" {
    local banner; banner="$(printf 'WELCOME %.0s' {1..40})"
    git_err_line "$banner"$'\ngit@h: Permission denied (publickey).\n'
    [[ "$GIT_ERR_LINE" == "WELCOME "* ]]
    [[ "$GIT_ERR_LINE" == *"Permission denied (publickey)." ]]
    banner="$(printf 'WELCOME %.0s' {1..400})"                      # past the 2000 characters read first
    git_err_line "$banner"$'\ngit@h: Permission denied (publickey).\n'
    [[ "$GIT_ERR_LINE" == *"Permission denied (publickey)." ]]
}

@test "#843 git_err_line: a cut inside the last line does not print it twice, and no line keeps its indent" {
    local a b; a="error: $(printf 'a%.0s' {1..193})" b="Another git process $(printf 'b%.0s' {1..80}) may be stale"
    git_err_line "$a"$'\n'"$b"
    [ "$GIT_ERR_LINE" = "$a | $b" ]
    b="error: $(printf 'c%.0s' {1..300}) END"                       # a long last line gets what the 240 leave, and shows its cut
    git_err_line $'From /x/y\n'"$b"
    [ "${#GIT_ERR_LINE}" -ge 240 ]
    [ "${#GIT_ERR_LINE}" -le 363 ]
    [[ "$GIT_ERR_LINE" == "From /x/y | error: ccc"*"c…" ]]
    git_err_line "$b"                                               # so does a single long line
    [ "$GIT_ERR_LINE" = "${b:0:239}…" ]
    git_err_line $'error: try running\n  \'git remote prune origin\' to fix it'
    [ "$GIT_ERR_LINE" = "error: try running | 'git remote prune origin' to fix it" ]
}

@test "#843 git_err_line removes the user part of a URL" {
    git_err_line "fatal: unable to access 'https://TOKEN@host/x': 403"
    [[ "$GIT_ERR_LINE" != *TOKEN* ]]
    [[ "$GIT_ERR_LINE" == *"https://host/x"* ]]
    git_err_line "a https://user:SECRET@host/x b https://TOKEN@host/y"
    [[ "$GIT_ERR_LINE" != *SECRET* ]]
    [[ "$GIT_ERR_LINE" != *TOKEN* ]]
    [[ "$GIT_ERR_LINE" == *"https://host/x b https://host/y"* ]]
    git_err_line "https://host/a@b"
    [ "$GIT_ERR_LINE" = "https://host/a@b" ]
}

@test "#843 net_capture: a detached process that keeps the output open does not outlast the bound" {
    # A pipe capture waits for every holder of the pipe, so a process git leaves behind would
    # hold the step past the bound (measured at the improve step: 8 s against 2 s).
    printf '%s\n' '#!/usr/bin/env bash' 'setsid sleep 20 &' 'echo $! > "$DEVAGENT_TMP/holder.pid"' 'echo cause >&2' \
        > "$DEVAGENT_TMP/holder"
    chmod +x "$DEVAGENT_TMP/holder"
    export DEVAGENT_TMP
    local t0=$SECONDS rc=0
    net_capture bounded_call 2 "$DEVAGENT_TMP/holder" || rc=$?
    local took=$((SECONDS - t0))
    pkill -s "$(cat "$DEVAGENT_TMP/holder.pid")" 2>/dev/null || kill "$(cat "$DEVAGENT_TMP/holder.pid")" 2>/dev/null || true
    [ "$rc" -eq 0 ]
    [ "$NET_ERR" = cause ]
    [ "$took" -lt 10 ]
}

@test "#843 net_capture: stdout, stderr and the exit code come back apart" {
    local rc=0
    net_capture bash -c 'echo out; echo err >&2; exit 7' || rc=$?
    [ "$rc" -eq 7 ]
    [ "$NET_OUT" = out ]
    [ "$NET_ERR" = err ]
}

@test "#843 upstream_branch_tip, a held ref lock: the reason quotes git" {
    _origin660
    local tip; tip="$(_move660)"
    git -C "$REPO" update-ref -d refs/remotes/origin/main
    mkdir -p "$REPO/.git/refs/remotes/origin"
    : > "$REPO/.git/refs/remotes/origin/main.lock"
    upstream_branch_tip "$REPO" main 5
    [ "$UPSTREAM_TIP" = "$tip" ]
    [ "$UPSTREAM_FETCH_RC" = 1 ]
    [[ "$UPSTREAM_TIP_WHY" == "the refresh fetch exited 1: "* ]]
    # git 2.53 words a held ref lock as "fetching ref <ref> failed: reference already exists"
    [[ "$UPSTREAM_TIP_WHY" =~ "cannot lock ref"|"fetching ref refs/remotes/origin/main failed: " ]]
}

@test "#843 upstream_branch_tip, an old git: the reason quotes unknown option" {
    _origin660
    _move660 >/dev/null
    printf '%s\n' '#!/usr/bin/env bash' 'case " $* " in *" fetch "*)' \
        '  printf "%s\n" "error: unknown option \`no-write-fetch-head'"'"'" "usage: git fetch [<options>]" "" "    -v, --verbose   be more verbose" >&2; exit 129 ;; esac' \
        'exec git "$@"' > "$DEVAGENT_TMP/old-git"
    chmod +x "$DEVAGENT_TMP/old-git"
    DEVAGENT_GIT="$DEVAGENT_TMP/old-git" upstream_branch_tip "$REPO" main 5
    [[ "$UPSTREAM_TIP_WHY" == "the refresh fetch exited 129: "* ]]
    [[ "$UPSTREAM_TIP_WHY" == *"unknown option"* ]]
    [[ "$UPSTREAM_TIP_WHY" != *$'\n'* ]]
}

@test "#843 upstream_fetch: a hung fetch is cut off, status failed, warn names the timeout" {
    _origin660
    _hang660
    local t0=$SECONDS
    DEVAGENT_GIT="$DEVAGENT_TMP/hang-git" DEVAGENT_FETCH_TIMEOUT=2 upstream_fetch "$REPO" origin 2>"$DEVAGENT_TMP/err"
    [ $((SECONDS - t0)) -lt 15 ]
    [ "$UPSTREAM_FETCH_STATUS" = failed ]
    run cat "$DEVAGENT_TMP/err"
    [[ "$output" == *"upstream_fetch: fetch of 'origin' failed (timed out after 2s; DEVAGENT_FETCH_TIMEOUT); behind-counts may be stale"* ]]
}

@test "#843 upstream_fetch without timeout(1): failed, names the tool, never fetches" {
    _origin660
    _argv660
    load 'lib/doctor-harness'
    curated_path_without timeout
    if command -v timeout; then false; fi
    DEVAGENT_GIT="$DEVAGENT_STUB_BIN/git-argv660" upstream_fetch "$REPO" origin 2>"$DEVAGENT_TMP/err"
    [ "$UPSTREAM_FETCH_STATUS" = failed ]
    devagent_assert_logged "[remote][get-url][origin]"     # the recording git WAS used
    devagent_refute_logged "[fetch]"
    run cat "$DEVAGENT_TMP/err"
    [[ "$output" == *"fetch of 'origin' failed (timeout(1) not on PATH, so the fetch cannot be bounded)"* ]]
}

@test "#843 upstream_fetch dies on a bad knob before any fetch; with no remote it does not" {
    _origin660
    _argv660
    DEVAGENT_GIT="$DEVAGENT_STUB_BIN/git-argv660" DEVAGENT_FETCH_TIMEOUT=abc run upstream_fetch "$REPO" origin
    [ "$status" -eq 1 ]
    [[ "$output" == *"DEVAGENT_FETCH_TIMEOUT"* ]]
    devagent_refute_logged "[fetch]"
    DEVAGENT_FETCH_TIMEOUT=abc run upstream_fetch "$REPO" no-such-remote
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}
