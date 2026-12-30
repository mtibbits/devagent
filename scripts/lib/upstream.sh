#!/usr/bin/env bash
# scripts/lib/upstream.sh — detect drift of a base branch behind the upstream
# default branch, and probe branch/upstream conflicts without touching the
# working tree (issue #26). All helpers fail SAFE: unresolvable refs or an
# unavailable git feature yield "unknown" (empty / no-conflict), never a block.

: "${DEVAGENT_GIT:=git}"
# Fallback warn and die when sourced standalone (e.g. unit tests). The workflow scripts
# source lib/io.sh first, so the real ones are already defined there.
command -v warn >/dev/null 2>&1 || warn() { printf '%s\n' "$*" >&2; }
command -v die >/dev/null 2>&1 || die() { printf '%s\n' "$*" >&2; exit 1; }

# upstream_remote_configured <work_dir> <remote> — rc 0 iff <remote> is configured in
# <work_dir>'s repo (#660). The ONE predicate for "is there a remote to ask": the skip in
# upstream_fetch and the (no-origin) arm of upstream_branch_tip both read it, so the two
# cannot disagree about which trees have an origin (register Issue-565).
upstream_remote_configured() {
    "$DEVAGENT_GIT" -C "$1" remote get-url "$2" >/dev/null 2>&1
}

# upstream_fetch <work_dir> <remote> — best-effort; never fatal, but for a bad
# DEVAGENT_FETCH_TIMEOUT (fetch_timeout_resolve). Silent no-op when <remote> is empty or
# not configured (only warn when a *configured* remote's fetch actually fails). #590:
# records which branch it took in UPSTREAM_FETCH_STATUS — "skipped" (no/unconfigured
# remote), "ok", or "failed" — so an artifact can say whether its counts follow a fresh
# fetch or the last-known remote state (setter-global: survives no `$(...)`). #843: the
# fetch cannot prompt and is bounded, so an ssh passphrase or host-key prompt, an askpass
# helper or a black-holed connection fails too; with no timeout(1) it is not run ("failed").
# The warn says why, with git's own text.
# shellcheck disable=SC2034  # UPSTREAM_FETCH_STATUS is the return channel — read by rederive.sh (#590)
upstream_fetch() {
    local work_dir="$1" remote="${2:-}" rc=0 why
    UPSTREAM_FETCH_STATUS="skipped"
    [ -n "$remote" ] || return 0
    upstream_remote_configured "$work_dir" "$remote" || return 0
    fetch_timeout_resolve
    UPSTREAM_FETCH_STATUS="failed"
    if ! command -v timeout >/dev/null 2>&1; then
        why="timeout(1) not on PATH, so the fetch cannot be bounded"
    else
        net_capture _upstream_bounded "$work_dir" "$FETCH_TIMEOUT_SECS" fetch --quiet "$remote" || rc=$?
        case "$rc" in
            0)       UPSTREAM_FETCH_STATUS="ok"; return 0 ;;
            124|137) why="timed out after ${FETCH_TIMEOUT_SECS}s; DEVAGENT_FETCH_TIMEOUT" ;;
            *)       git_err_line "$NET_ERR"
                     why="git fetch exited $rc${GIT_ERR_LINE:+: $GIT_ERR_LINE}" ;;
        esac
    fi
    warn "upstream_fetch: fetch of '$remote' failed ($why); behind-counts may be stale"
    return 0
}

# bounded_call <secs> <cmd> [args...]   (#660, #782)
# THE home for a network call that must not hang an unattended chain: `timeout -k 5
# <secs>` (which also ends an ssh passphrase/host-key prompt, an askpass helper, or a
# black-holed connection; under Git Bash it also ends a native gh.exe/jq.exe grandchild,
# measured Issue-782). stdout and stderr pass through untouched; the rc is the command's.
# Exit 124, or 137 after the KILL, means the bound expired. Needs timeout(1) on PATH;
# callers check that first (upstream_branch_tip, upstream_fetch, baseline_resolve, ci_read,
# ship.sh, mergetoall.sh).
# timeout(1) gives the command its own process group: a Ctrl-C reaches the caller only,
# which goes on when the call returns unless it traps INT (ship.sh and mergetoall.sh do) or
# made the call through net_capture, after which bash ends it (#843).
bounded_call() {
    local secs="$1"; shift
    timeout -k 5 "$secs" "$@"
}

# bounded_now_us — set BOUNDED_NOW_US to the wall clock in microseconds (#1148):
# EPOCHREALTIME on bash 5, else whole seconds from printf's %(%s)T, no fork (under
# bash 4.4 a bound built on it can overrun by under 1 s). SETTER-GLOBAL: call it bare.
bounded_now_us() {
    if [ -n "${EPOCHREALTIME:-}" ]; then
        BOUNDED_NOW_US="${EPOCHREALTIME//[.,]/}"
    else
        printf -v BOUNDED_NOW_US '%(%s)T000000' -1
    fi
}

# bounded_secs_left <deadline_us> [<max_secs>] — set BOUNDED_SECS to the time left
# before <deadline_us>, as a decimal number of seconds for bounded_call (six places),
# never more than <max_secs> (a wall clock stepped backwards would otherwise stretch
# it). rc 1 with BOUNDED_SECS empty when under 1 s is left: GNU timeout reads a bound
# of 0 as no bound at all, so no call starts then (#1148 rule 6). SETTER-GLOBAL: call
# it bare.
bounded_secs_left() {
    local left
    bounded_now_us
    left=$(( $1 - BOUNDED_NOW_US ))
    if [ -n "${2:-}" ] && [ "$left" -gt $(( $2 * 1000000 )) ]; then left=$(( $2 * 1000000 )); fi
    BOUNDED_SECS=""
    [ "$left" -ge 1000000 ] || return 1
    printf -v BOUNDED_SECS '%d.%06d' $((left / 1000000)) $((left % 1000000))
}

# fetch_timeout_resolve — set FETCH_TIMEOUT_SECS from DEVAGENT_FETCH_TIMEOUT (default 30),
# the bound on each unattended git fetch (#660, #843). THE one validator: a value that is
# not a positive integer dies, before any network call. A caller checks it only when its
# run may start such a fetch. SETTER-GLOBAL, and it dies: call it bare, never in `$( )`.
fetch_timeout_resolve() {
    local LC_ALL=C                                 # [0-9] is ASCII digits only
    FETCH_TIMEOUT_SECS="${DEVAGENT_FETCH_TIMEOUT:-30}"
    [[ "$FETCH_TIMEOUT_SECS" =~ ^[1-9][0-9]*$ ]] \
        || die "DEVAGENT_FETCH_TIMEOUT must be a positive integer (seconds), got '$FETCH_TIMEOUT_SECS' — it bounds each unattended git fetch (#660, #843). Unset it for the default, 30. Nothing was fetched."
}

# net_capture <cmd> [args...]   (#843)
# Run <cmd>, stdin from /dev/null, and keep its output: sets NET_OUT and NET_ERR, returns its
# exit code. Both
# streams go to files, not to the `$( )` pipe: a process that git leaves behind (an ssh
# connection master) can keep a pipe open, and `$( )` waits for it past the bound. The
# `$( )` stays because bash then ends the script on a Ctrl-C once <cmd> returns, instead of
# going on to the next line. The temp dir (mode 0700) then stays behind. With no temp dir,
# stderr is lost and stdout is piped.
# SETTER-GLOBALS: call it bare.
net_capture() {
    local dir none rc=0
    NET_OUT=""; NET_ERR=""
    if dir="$(mktemp -d 2>/dev/null)"; then
        # shellcheck disable=SC2034  # none: the substitution is only there for Ctrl-C
        none="$("$@" </dev/null >"$dir/out" 2>"$dir/err")" || rc=$?
        # The group hides bash's own warning about a NUL byte, which it drops.
        { NET_OUT="$(<"$dir/out")"; NET_ERR="$(<"$dir/err")"; } 2>/dev/null || true
        rm -rf "$dir"
    else
        NET_OUT="$("$@" </dev/null 2>/dev/null)" || rc=$?
    fi
    return "$rc"
}

# _git_err_clean <line> — set _GIT_ERR_CLEAN to <line> fit for a message: tabs to blanks, no
# control characters, no leading blanks, and no user part in a URL (a token can be the user
# name). Empty when blank.
_git_err_clean() {
    local l="${1//$'\t'/ }"
    l="${l//[[:cntrl:]]/}"
    while [[ "$l" =~ ^(.*://)[^/@[:space:]]*@(.*)$ ]]; do l="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"; done
    _GIT_ERR_CLEAN="${l#"${l%%[![:space:]]*}"}"
}

# _git_err_cut <text> <n> — set _GIT_ERR_CUT to <text>, in at most <n> characters; a cut one ends `…`.
_git_err_cut() {
    _GIT_ERR_CUT="$1"
    [ "${#1}" -le "$2" ] || _GIT_ERR_CUT="${1:0:$(($2 - 1))}…"
}

# git_err_line <text>   (#843)
# Set GIT_ERR_LINE to git's error text as one safe line for a message, or empty: the lines
# joined with ` | `. git and ssh print the cause first, so the head is kept (240 characters);
# a server banner can come before the verdict, so a text cut there also keeps its last line.
# For messages only: no decision reads it (conn_diag_message gets the full text).
git_err_line() {
    local text="$1" tail line last room before=""   # before: the joined lines but the last
    GIT_ERR_LINE=""
    while IFS= read -r line; do
        _git_err_clean "$line"
        [ -n "$_GIT_ERR_CLEAN" ] || continue
        before="$GIT_ERR_LINE"
        GIT_ERR_LINE+="${GIT_ERR_LINE:+ | }$_GIT_ERR_CLEAN"
    done <<<"${text:0:2000}"
    [ "${#text}" -gt 2000 ] || [ "${#GIT_ERR_LINE}" -gt 240 ] || return 0
    tail="$text"; [ "${#text}" -le 2000 ] || tail="${text: -2000}"
    last=""
    while IFS= read -r line; do
        _git_err_clean "$line"
        [ -z "$_GIT_ERR_CLEAN" ] || last="$_GIT_ERR_CLEAN"
    done <<<"$tail"
    if [ "${#text}" -le 2000 ] && [ "${#before}" -le 240 ]; then
        room=$((240 - ${#before}))                  # the cut falls inside the last line
        [ "$room" -ge 120 ] || room=120
        _git_err_cut "$last" "$room"
        GIT_ERR_LINE="$before${before:+ | }$_GIT_ERR_CUT"
        return 0
    fi
    _git_err_cut "$last" 120
    GIT_ERR_LINE="${GIT_ERR_LINE:0:240}"
    [[ "$GIT_ERR_LINE" == *"$_GIT_ERR_CUT"* ]] || GIT_ERR_LINE+=" … $_GIT_ERR_CUT"
}

# bounded_git <secs> <git args...>   (#843)
# bounded_call for git: GIT_TERMINAL_PROMPT=0, git's stdout and stderr pass through. The
# caller keeps stderr (net_capture) or drops it.
bounded_git() {
    local secs="$1"; shift
    GIT_TERMINAL_PROMPT=0 bounded_call "$secs" "$DEVAGENT_GIT" "$@"
}

# _upstream_bounded <work_dir> <secs> <git args...>   (#660) — bounded_git in <work_dir>.
_upstream_bounded() {
    local work_dir="$1" secs="$2"; shift 2
    bounded_git "$secs" -C "$work_dir" "$@"
}

# upstream_fetch_base <tree> <base_ref> <secs>   (#1125; extracted from rebaseline.sh)
# Best-effort, bounded refresh of a base ref like `origin/master`: only the one branch,
# into its remote-tracking ref, no FETCH_HEAD (as upstream_branch_tip, #660). A ref with
# no remote prefix, or whose prefix is not a configured remote, is a local ref: nothing
# to fetch. SETTER-GLOBALS — never command-substitute this (register Issue-282):
#   BASE_FETCH         ok | skipped | failed | notimeout (timeout(1) missing: no fetch)
#   BASE_FETCH_WHY     "timed out after <secs>s" | "git fetch exited <rc>" |
#                      "timeout(1) not on PATH, so the fetch cannot be bounded"
#                      (empty for ok/skipped)
#   BASE_FETCH_REMOTE  the remote name (empty when the ref has no remote prefix)
# shellcheck disable=SC2034  # the return channel — read by rebaseline.sh, preship-verified-head.sh, mergemr.sh
upstream_fetch_base() {
    local tree="$1" base_ref="$2" secs="$3" rbranch f_rc=0
    BASE_FETCH=skipped; BASE_FETCH_WHY=""; BASE_FETCH_REMOTE=""
    case "$base_ref" in */*) ;; *) return 0 ;; esac
    BASE_FETCH_REMOTE="${base_ref%%/*}"; rbranch="${base_ref#*/}"
    upstream_remote_configured "$tree" "$BASE_FETCH_REMOTE" || return 0
    if ! command -v timeout >/dev/null 2>&1; then
        BASE_FETCH=notimeout; BASE_FETCH_WHY="timeout(1) not on PATH, so the fetch cannot be bounded"; return 0
    fi
    _upstream_bounded "$tree" "$secs" fetch --quiet --no-write-fetch-head \
        "$BASE_FETCH_REMOTE" "+refs/heads/$rbranch:refs/remotes/$BASE_FETCH_REMOTE/$rbranch" </dev/null >/dev/null 2>&1 || f_rc=$?
    case "$f_rc" in
        0)       BASE_FETCH=ok ;;
        124|137) BASE_FETCH=failed; BASE_FETCH_WHY="timed out after ${secs}s" ;;
        *)       BASE_FETCH=failed; BASE_FETCH_WHY="git fetch exited $f_rc" ;;
    esac
}

# _upstream_fetch_branch <work_dir> <secs> <branch>   (#660; split out for #1148)
# The ONE narrow fetch: origin's <branch> into refs/remotes/origin/<branch>, bounded, no
# FETCH_HEAD, stdout dropped, stderr passed on. Returns git's rc (124/137: the bound expired).
_upstream_fetch_branch() {
    _upstream_bounded "$1" "$2" fetch --quiet --no-write-fetch-head origin \
        "+refs/heads/${3}:refs/remotes/origin/${3}" >/dev/null
}

# upstream_branch_tip <work_dir> <branch> <timeout_secs> [<deadline_us>]   (#660, #1148)
# What `origin` says about <branch> right now. SETTER-GLOBALS — never command-substitute
# this (register Issue-282):
#   UPSTREAM_TIP      <sha>          origin's <branch>, as its ls-remote printed it
#                     (no-origin)    no `origin` remote: the single-tree case, nothing to ask
#                     (unreachable)  origin did not answer within the bound, or failed
#                     (unpushed)     origin answered that it has no <branch>
#   UPSTREAM_TIP_WHY  each reason below that names an exit or a timeout ends `: <git's own
#                     text>` (git_err_line) when git printed any (#843).
#                     "no remote is named origin (remotes: …)" for a (no-origin) tree that
#                     HAS remotes (a `clone -o upstream`, a renamed remote: not the silent
#                     single-tree case, step-15 review); "timed out after <secs>s" |
#                     "git ls-remote exited <rc>" for
#                     (unreachable); "the refresh fetch exited <rc>" when a <sha> could not
#                     be fetched (the caller then cannot compare, and refuses)
#   UPSTREAM_ASK_RC   the ls-remote's exit code (empty when origin was not asked) (#1148)
#   UPSTREAM_FETCH_RC the refresh fetch's exit code; empty when no fetch was needed, and
#                     `budget` when <deadline_us> left under 1 s for it (#1148: the caller
#                     tells a spent budget from a failed fetch by this code, never by _WHY)
# With <deadline_us> (bounded_now_us units) the fetch is bounded by what is left of it
# (bounded_secs_left), capped at <timeout_secs>; the ls-remote keeps <timeout_secs>.
# The 3-argument call is unchanged.
# One question, by EXIT CODE: a bounded `ls-remote --exit-code origin refs/heads/<branch>`
# (0 = the tip, 2 = its documented "no matching ref", 124/137 = the bound expired) — the
# same command the preship verifier runs to attest. Then only when HEAD does not already
# contain that tip (behind, diverged, or the object is not here yet) is the ONE branch
# fetched, `+refs/heads/<branch>:refs/remotes/origin/<branch>` with --no-write-fetch-head
# (git >= 2.29): so the caller can tell behind from diverged, and the printed remedy's
# origin/<branch> is current even under a narrowed configured refspec (measured, Issue-660
# draft). That ref is the only thing this ever writes: no prune (a ref another refspec
# wrote under refs/remotes/origin/, e.g. pull-request heads, or one the user keeps after
# its branch went, survives), no FETCH_HEAD (a concurrent `git pull` in a shared tree
# reads it), and nothing at all when the tree is already fresh (whole-branch review and
# quality, 2026-09-27; the pruned all-heads fetch this replaced did all three).
# Returns 3 with UPSTREAM_TIP empty when origin exists but timeout(1) is not on PATH: the
# call cannot be bounded, and #660 exists to rule an unbounded one out. Every other
# outcome returns 0; the caller decides what a tip means (run-suite refuses a HEAD that
# does not contain it).
# Stated blind spot: in a SHALLOW clone a tip older than the shallow boundary is not
# visible as an ancestor, so the caller's is-ancestor refuses (the fail-closed direction).
# shellcheck disable=SC2034  # UPSTREAM_TIP/_WHY/_ASK_RC/_FETCH_RC are the return channel — read by run-suite.sh (#660), devdoc_sync (#1148)
upstream_branch_tip() {
    local work_dir="$1" branch="$2" secs="$3" deadline="${4:-}" out="" rc=0
    UPSTREAM_TIP=""; UPSTREAM_TIP_WHY=""; UPSTREAM_ASK_RC=""; UPSTREAM_FETCH_RC=""
    if ! upstream_remote_configured "$work_dir" origin; then
        UPSTREAM_TIP="(no-origin)"
        out="$("$DEVAGENT_GIT" -C "$work_dir" remote 2>/dev/null | tr '\n' ' ')" || out=""
        out="${out% }"
        [ -z "$out" ] || UPSTREAM_TIP_WHY="no remote is named origin (remotes: $out)"
        return 0
    fi
    command -v timeout >/dev/null 2>&1 || return 3
    net_capture _upstream_bounded "$work_dir" "$secs" ls-remote --exit-code origin "refs/heads/${branch}" || rc=$?
    UPSTREAM_ASK_RC="$rc"
    git_err_line "$NET_ERR"
    case "$rc" in
        0)       UPSTREAM_TIP="$(printf '%s\n' "$NET_OUT" | awk -v r="refs/heads/${branch}" '$2 == r { print $1; exit }')" ;;
        2)       UPSTREAM_TIP="(unpushed)"; return 0 ;;
        124|137) UPSTREAM_TIP="(unreachable)"; UPSTREAM_TIP_WHY="timed out after ${secs}s${GIT_ERR_LINE:+: $GIT_ERR_LINE}"; return 0 ;;
        *)       UPSTREAM_TIP="(unreachable)"; UPSTREAM_TIP_WHY="git ls-remote exited $rc${GIT_ERR_LINE:+: $GIT_ERR_LINE}"; return 0 ;;
    esac
    if [ -z "$UPSTREAM_TIP" ]; then
        UPSTREAM_TIP="(unreachable)"; UPSTREAM_TIP_WHY="git ls-remote exited 0 without a refs/heads/${branch} line"
        return 0
    fi
    "$DEVAGENT_GIT" -C "$work_dir" merge-base --is-ancestor "$UPSTREAM_TIP" HEAD 2>/dev/null && return 0
    rc=0
    if [ -n "$deadline" ]; then
        if ! bounded_secs_left "$deadline" "$secs"; then
            UPSTREAM_FETCH_RC=budget; UPSTREAM_TIP_WHY="the time budget left under 1s for the refresh fetch"
            return 0
        fi
        secs="$BOUNDED_SECS"
    fi
    net_capture _upstream_fetch_branch "$work_dir" "$secs" "$branch" || rc=$?
    UPSTREAM_FETCH_RC="$rc"
    git_err_line "$NET_ERR"
    [ "$rc" -eq 0 ] || UPSTREAM_TIP_WHY="the refresh fetch exited $rc${GIT_ERR_LINE:+: $GIT_ERR_LINE}"
    return 0
}

# upstream_behind_count <work_dir> <base_ref> <upstream_ref>
#   echoes # commits in <upstream_ref> not reachable from <base_ref>.
#   Empty string if either ref can't be resolved (caller: unknown -> skip).
upstream_behind_count() {
    local work_dir="$1" base="$2" up="$3"
    "$DEVAGENT_GIT" -C "$work_dir" rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1 || { printf ''; return 0; }
    "$DEVAGENT_GIT" -C "$work_dir" rev-parse --verify --quiet "$up^{commit}"   >/dev/null 2>&1 || { printf ''; return 0; }
    "$DEVAGENT_GIT" -C "$work_dir" rev-list --count "$base..$up" 2>/dev/null || printf ''
}

# is_fast_forward <work_dir> <from_ref> <to_ref>
#   return 0 if <from_ref> is an ancestor of <to_ref> (so <from_ref> can be
#   fast-forwarded to <to_ref>); 1 otherwise — including unresolvable refs
#   (fail safe: "can't prove a clean FF" -> caller hard-stops rather than
#   pushing into a guaranteed-or-possible non-FF reject).
is_fast_forward() {
    local work_dir="$1" from="$2" to="$3"
    "$DEVAGENT_GIT" -C "$work_dir" rev-parse --verify --quiet "$from^{commit}" >/dev/null 2>&1 || return 1
    "$DEVAGENT_GIT" -C "$work_dir" rev-parse --verify --quiet "$to^{commit}"   >/dev/null 2>&1 || return 1
    "$DEVAGENT_GIT" -C "$work_dir" merge-base --is-ancestor "$from" "$to"
}

# branch_conflicts_upstream <work_dir> <branch> <upstream_ref>
#   return 0 (true)  if merging <upstream_ref> into <branch> would conflict;
#   return 1 (false) if it merges cleanly OR cannot be determined (fail safe).
#   Uses `git merge-tree --write-tree` (git >= 2.38); no working-tree mutation.
branch_conflicts_upstream() {
    local work_dir="$1" branch="$2" up="$3" rc
    "$DEVAGENT_GIT" -C "$work_dir" rev-parse --verify --quiet "$branch^{commit}" >/dev/null 2>&1 || return 1
    "$DEVAGENT_GIT" -C "$work_dir" rev-parse --verify --quiet "$up^{commit}"     >/dev/null 2>&1 || return 1
    "$DEVAGENT_GIT" -C "$work_dir" merge-tree --write-tree "$branch" "$up" >/dev/null 2>&1
    rc=$?
    [ "$rc" -eq 1 ] && return 0   # exactly 1 = conflicts; 0 = clean; >1 = error -> fail safe
    return 1
}
