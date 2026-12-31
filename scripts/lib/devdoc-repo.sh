#!/usr/bin/env bash
# scripts/lib/devdoc-repo.sh — the devDoc repository discipline (#749).
# Every devagent write into the shared devDoc repository goes through here:
# read-only git calls that never take git's optional index lock, the ONE
# definition of the paths a cleanup owns, the mid-merge check, the ONE add and
# commit (devdoc_commit_paths, #1056), and the best-effort one-folder commit of
# filing and ship (#1055).
# Needs io.sh (die/warn/info). Safe to source multiple times.

: "${DEVAGENT_GIT:=git}"
# #1148: the devDoc sync reuses the bounded network calls and git's merge parser. Both
# files define functions only.
# #1199: ${BASH_SOURCE[0]%/*} names dirname's directory (no fork) when the path
# holds a /, no backslash (Git Bash's dirname splits on it too), and does not
# end in / (devagent_parent_into's rule). _DEVDOC_LIB (#1365) is this directory, where
# the entry merger devdoc-merge.py lives.
if [[ ${BASH_SOURCE[0]} == */*[!/] && ${BASH_SOURCE[0]} != *\\* ]]; then
  _DEVDOC_LIB="${BASH_SOURCE[0]%/*}"
else
  _DEVDOC_LIB="$(dirname "${BASH_SOURCE[0]}")"
fi
# shellcheck source=/dev/null
. "$_DEVDOC_LIB/upstream.sh"
# shellcheck source=/dev/null
. "$_DEVDOC_LIB/merge-forward.sh"

# _DSE_ENTRY_PATH_RE (#1365): the devDoc paths a sync may merge by entry, a project's
# WBS.md and WBS-ownership.jsonl and a pothole register (a project layer under its
# folder, the shared workflow layer at the top). A register is eligible only when
# potholes.sh is loaded and the resolved config names the file as a layer.
_DSE_ENTRY_PATH_RE='^([^/]+/)?(WBS\.md|WBS-ownership\.jsonl|templates/potholes\.md)$'

# devdoc_git_ro <git args…> — a READ-ONLY git call. GIT_OPTIONAL_LOCKS=0 stops
# `status` from refreshing and rewriting the index (taking index.lock), so a
# read can never collide with another session's add/commit.
devdoc_git_ro() { GIT_OPTIONAL_LOCKS=0 "$DEVAGENT_GIT" "$@"; }

# devdoc_repo_top <path> — canonical (pwd -P) toplevel of the git repository
# holding the nearest EXISTING ancestor of <path> (the path itself may not
# exist yet). rc 1 and no output outside a repo. One home for the rule
# (register Issue-565).
devdoc_repo_top() {
    local d="${1:-}" top
    while [ -n "$d" ] && [ ! -d "$d" ] && [ "$d" != / ]; do d="$(dirname "$d")"; done
    [ -d "$d" ] || return 1
    top="$(devdoc_git_ro -C "$d" rev-parse --show-toplevel 2>/dev/null)" || return 1
    [ -n "$top" ] || return 1          # `cd ""` would succeed in place (Issue-571)
    ( cd "$top" 2>/dev/null && pwd -P )
}

# devdoc_rel <repo_top> <path> — <path> relative to <repo_top> (from
# devdoc_repo_top); rc 1 when <path> is outside it. <path>'s parent must exist.
# Git derives both the prefix and the toplevel, never a string compare of a
# typed path: on a case-insensitive filesystem a config path in another
# letter case (or a junction / 8.3 form) names the same directory, and
# `pwd -P` keeps the typed form while git reports the on-disk one.
devdoc_rel() {
    local top="$1" p="$2" d leaf="" pre t
    if [ -d "$p" ]; then d="$p"; else d="$(dirname "$p")"; leaf="$(basename "$p")"; fi
    [ -d "$d" ] || return 1
    t="$(devdoc_repo_top "$d")" || return 1
    [ "$t" = "$top" ] || return 1
    pre="$(devdoc_git_ro -C "$d" rev-parse --show-prefix 2>/dev/null)" || return 1
    pre="${pre%/}"
    if [ -n "$leaf" ]; then pre="${pre:+$pre/}$leaf"; fi
    printf '%s\n' "${pre:-.}"
}

# devdoc_owned_pathspecs <devdoc_dir> <issue_dir> — fill DEVDOC_OWNED=() with
# the paths a cleanup of <issue_dir> owns, as `:(top,literal)<repo-rel>`
# pathspecs (cwd-independent, no glob magic): the issue dir, plus
# <devdoc_dir>/WBS.md and <devdoc_dir>/WBS-ownership.jsonl (#754's estimate
# ownership record) each when it has changes, an untracked file included (the
# reconcile's and the step-7 copy's output, and any hand edit riding with
# them). THE ONE DEFINITION OF THE OWNED SET — a new owned path joins here.
# rc 1 outside a repo; rc 2 when the issue dir is outside the repo holding
# devdoc_dir; rc 3 when `git status` failed (#1056): which files changed is then
# unknown and DEVDOC_OWNED is not usable, never the set without them.
devdoc_owned_pathspecs() {
    local devdoc_dir="$1" issue_dir="$2" top rel spec name st
    DEVDOC_OWNED=()
    top="$(devdoc_repo_top "$devdoc_dir")" || return 1
    rel="$(devdoc_rel "$top" "$issue_dir")" || return 2
    [ "$rel" != . ] || return 2        # the issue dir IS the repo: no narrower scope exists
    DEVDOC_OWNED+=(":(top,literal)$rel")
    for name in WBS.md WBS-ownership.jsonl; do
        if rel="$(devdoc_rel "$top" "$devdoc_dir/$name")"; then
            spec=":(top,literal)$rel"
            st="$(devdoc_git_ro -C "$top" status --porcelain -- "$spec")" || return 3
            if [ -n "$st" ]; then DEVDOC_OWNED+=("$spec"); fi
        fi
    done
}

# DEVDOC_UNOWNED_WARN_DAYS — a unit with no file newer than this many days,
# and not in flight, turns the unowned report into a warning.
DEVDOC_UNOWNED_WARN_DAYS=7

# _devdoc_unit_in_flight <project> <devdoc_dir> <unit> — rc 0 when <unit> is
# work some session still owns: a capture not yet filed (no filed.toml), or an
# issue dir with a [context] table, a parked or [pulled] entry (#1155), or the
# shared active_issue.
# Top-level files are never in flight. Needs state.sh.
_devdoc_unit_in_flight() {
    local project="$1" devdoc_dir="$2" unit="$3" name
    case "$unit" in
        Captures/*/) [ ! -e "$devdoc_dir/${unit}filed.toml" ]; return ;;
        */) name="${unit%/}" ;;
        *) return 1 ;;
    esac
    state_context_has "$project" "$name" && return 0
    state_list_parked "$project" | grep -qxF -- "$name" && return 0
    state_is_pulled "$project" "$name" && return 0
    [ "$(state_get "$project" active_issue 2>/dev/null || true)" = "$name" ]
}

# devdoc_unowned_report <project> <devdoc_dir> <issue> [<exclude pathspec>…]
# — report (never commit) the changed paths under <devdoc_dir> this cleanup
# does not own: DEVDOC_OWNED (from devdoc_owned_pathspecs) and the exclude
# pathspecs (the register layer files, the drain's to commit) are left out, as
# are devagent's own WBS lock/temp files. Paths are grouped into units —
# `Captures/<slug>/`, `<first component>/`, or a top-level file — and counted
# on ONE line: info, or warn when a unit is older than
# DEVDOC_UNOWNED_WARN_DAYS and not in flight. Prints nothing when there are
# none. Runs from <devdoc_dir>.
devdoc_unowned_report() {
    local project="$1" devdoc_dir="$2" issue="$3"
    shift 3
    local prefix entry xy p skip_next=0 o orel unit u stale=() units=() owned=() n shown more msg
    local -A seen=()
    prefix="$(cd "$devdoc_dir" && devdoc_git_ro rev-parse --show-prefix 2>/dev/null)" || return 0
    for o in "${DEVDOC_OWNED[@]}"; do
        orel="${o#:(top,literal)}"; owned+=("${orel#"$prefix"}")
    done
    while IFS= read -r -d '' entry; do
        if [ "$skip_next" -eq 1 ]; then skip_next=0; continue; fi   # a rename's source path
        xy="${entry:0:2}"; p="${entry:3}"
        case "$xy" in R*|C*|?R|?C) skip_next=1 ;; esac
        p="${p#"$prefix"}"
        for orel in "${owned[@]}"; do
            case "$p" in "$orel"|"$orel"/*) continue 2 ;; esac
        done
        case "/$p" in */.devagent-wbs[-.]*) continue ;; esac
        case "$p" in
            Captures/*/*) unit="${p#Captures/}"; unit="Captures/${unit%%/*}/" ;;
            */*) unit="${p%%/*}/" ;;
            *) unit="$p" ;;
        esac
        [ -n "${seen[$unit]:-}" ] && continue
        seen[$unit]=1; units+=("$unit")
    done < <(cd "$devdoc_dir" && devdoc_git_ro status --porcelain -z --untracked-files=all -- . "$@")
    n="${#units[@]}"
    [ "$n" -gt 0 ] || return 0
    for u in "${units[@]}"; do
        # OLD: has a file, and none newer than the bound; nothing on disk is never old.
        [ -n "$(find "$devdoc_dir/$u" -type f -print -quit 2>/dev/null)" ] || continue
        [ -z "$(find "$devdoc_dir/$u" -type f -mtime "-$DEVDOC_UNOWNED_WARN_DAYS" -print -quit 2>/dev/null)" ] || continue
        _devdoc_unit_in_flight "$project" "$devdoc_dir" "$u" && continue
        stale+=("$u")
    done
    shown="$(printf '%s, ' "${units[@]:0:5}")"; shown="${shown%, }"
    more=""; [ "$n" -le 5 ] || more=" (+$((n - 5)) more)"
    msg="cleanup: $n unowned path(s) under $devdoc_dir left uncommitted (not $issue's): $shown$more"
    if [ "${#stale[@]}" -gt 0 ]; then
        u="$(printf '%s, ' "${stale[@]:0:5}")"; u="${u%, }"
        [ "${#stale[@]}" -le 5 ] || u="$u (+$((${#stale[@]} - 5)) more)"
        warn "$msg - older than $DEVDOC_UNOWNED_WARN_DAYS days and not in flight: $u; commit or remove them by hand"
    else
        info "$msg"
    fi
}

# ---------------------------------------------------------------------------
# The devDoc repository lock (#749; spec §3.3 "devDoc repository lock").
# ONE mkdir lock per repository, in the git COMMON dir so every linked worktree
# and every environment (Git Bash, WSL) sharing the repository resolves the
# same directory. Outside git: the side lock <devdoc_dir>/.devagent-wbs.lock.
# Reentrant through DEVAGENT_DEVDOC_LOCK_TOKEN: a child of the holder whose
# token matches the record neither acquires nor releases. No trap here —
# callers put devdoc_lock_release into their ONE EXIT trap.
# ---------------------------------------------------------------------------

# := so a re-source never forgets a lock this process holds.
: "${DEVDOC_LOCK_OWNED:=0}" "${DEVDOC_LOCK_PATH:=}" "${_DEVDOC_KNOBS_WARNED:=}"

# devdoc_in_git <dir> — rc 0: in a git repository (prints the canonical common
# dir); rc 1: no .git entry at <dir> or any ancestor; rc 2: a .git entry
# exists but rev-parse failed there (absent and cannot-determine are
# different states, register Issue-243 — never guessed as "outside git").
devdoc_in_git() {
    local dir="$1" d c up
    # resolve from the nearest EXISTING ancestor (a devdoc_dir not created yet)
    while [ -n "$dir" ] && [ ! -d "$dir" ]; do
        up="$(dirname "$dir")"; [ "$up" != "$dir" ] || break; dir="$up"
    done
    if c="$(cd "$dir" 2>/dev/null && c="$(devdoc_git_ro rev-parse --git-common-dir 2>/dev/null)" \
            && [ -n "$c" ] && cd "$c" && pwd -P)" && [ -n "$c" ]; then
        printf '%s\n' "$c"
        return 0
    fi
    d="$(cd "$dir" 2>/dev/null && pwd -P)" || d="$dir"
    while [ -n "$d" ]; do
        [ -e "$d/.git" ] && return 2
        up="$(dirname "$d")"
        [ "$up" != "$d" ] || break       # /, ., or a drive root: no further ancestor
        d="$up"
    done
    return 1
}

# devdoc_lock_path <devdoc_dir> — the lock directory for <devdoc_dir>.
# rc 2 (no output) when a .git entry exists but rev-parse fails; rc 3 when
# <devdoc_dir> is outside git and does not exist (the side lock needs it).
devdoc_lock_path() {
    local c rc=0
    c="$(devdoc_in_git "$1")" || rc=$?
    case "$rc" in
        0) printf '%s/devagent-devdoc.lock\n' "$c" ;;
        1) c="$(cd "$1" 2>/dev/null && pwd -P)" && [ -n "$c" ] || return 3   # the side lock needs the dir
           printf '%s/.devagent-wbs.lock\n' "$c" ;;
        *) return 2 ;;
    esac
}

# _devdoc_knob <env name> <default> <unit> <variable> — set <variable> to the env
# value (^[0-9]{1,5}$), or to <default> when it is unset or, with one warning per
# knob and process, invalid.
_devdoc_knob() {
    local v="${!1:-}" n="$2"
    if [[ "$v" =~ ^[0-9]{1,5}$ ]]; then
        n=$((10#$v))
    elif [ -n "$v" ] && [[ " $_DEVDOC_KNOBS_WARNED " != *" $1 "* ]]; then
        warn "$1='$v' is not a whole number of $3 (0-99999) - using $2"
        _DEVDOC_KNOBS_WARNED="$_DEVDOC_KNOBS_WARNED $1"
    fi
    printf -v "$4" '%s' "$n"
}

# _devdoc_lock_timeout — DEVDOC_LOCK_TIMEOUT_S from the env (0 = one attempt).
_devdoc_lock_timeout() { _devdoc_knob DEVAGENT_DEVDOC_LOCK_TIMEOUT 60 seconds DEVDOC_LOCK_TIMEOUT_S; }

# devdoc_lock_deadline_start — export DEVAGENT_DEVDOC_LOCK_DEADLINE (epoch
# seconds) as now + the bound, unless an earlier valid deadline is already
# set. A run that waits on the lock more than once (cleanup) calls this once,
# before its first lock section: every acquire in it and in its children then
# gives up by that one deadline, so the run's waits total at most the bound.
devdoc_lock_deadline_start() {
    local d="${DEVAGENT_DEVDOC_LOCK_DEADLINE:-}" mine
    _devdoc_lock_timeout
    bounded_now_us
    mine=$(( BOUNDED_NOW_US / 1000000 + DEVDOC_LOCK_TIMEOUT_S ))
    if [[ "$d" =~ ^[0-9]{1,12}$ ]] && [ "$((10#$d))" -lt "$mine" ]; then
        mine=$((10#$d))
    fi
    export DEVAGENT_DEVDOC_LOCK_DEADLINE="$mine"
}

# _devdoc_lock_field <lock path> <key> — one value from the holder record.
_devdoc_lock_field() {
    sed -n "s/^$2=//p" "$1/holder" 2>/dev/null | head -n 1
}

# _devdoc_lock_holder <lock path> — set _H_PID _H_HOST _H_ISSUE _H_START
# _H_CMD (first value per key, read in one pass); rc 1 when the record is
# absent or unreadable.
_devdoc_lock_holder() {
    local line k v
    _H_PID=; _H_HOST=; _H_ISSUE=; _H_START=; _H_CMD=
    [ -r "$1/holder" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in *=*) ;; *) continue ;; esac
        k="${line%%=*}"; v="${line#*=}"
        case "$k" in
            pid) [ -n "$_H_PID" ] || _H_PID="$v" ;;
            host) [ -n "$_H_HOST" ] || _H_HOST="$v" ;;
            issue) [ -n "$_H_ISSUE" ] || _H_ISSUE="$v" ;;
            start) [ -n "$_H_START" ] || _H_START="$v" ;;
            cmd) [ -n "$_H_CMD" ] || _H_CMD="$v" ;;
        esac
    done < "$1/holder" 2>/dev/null
    [ -n "$_H_PID" ] && [ -n "$_H_START" ]
}

# devdoc_lock_acquire <devdoc_dir> <issue|-> <rerun text> — rc 0 holding the
# lock (DEVDOC_LOCK_OWNED=1, DEVAGENT_DEVDOC_LOCK_TOKEN exported) or reentrant
# (the env token equals the record's: DEVDOC_LOCK_OWNED=0, nothing created);
# rc 1 timed out; rc 2 no lock location. rc 1/2 print their message and never
# die — the caller decides what a refusal means.
devdoc_lock_acquire() {
    local devdoc_dir="$1" issue="${2:--}" rerun="$3" path rc=0 tok end dl bound waited=0
    path="$(devdoc_lock_path "$devdoc_dir")" || rc=$?
    if [ "$rc" -eq 3 ]; then
        info "cannot determine the devdoc lock for $devdoc_dir: it is outside git and does not exist - create it or fix the configured devdoc_dir, then re-run $rerun"
        return 2
    elif [ "$rc" -ne 0 ]; then
        info "cannot determine the devdoc lock for $devdoc_dir: a .git entry exists but git rev-parse failed there - fix git (PATH, safe.directory) and re-run $rerun"
        return 2
    fi
    tok="${DEVAGENT_DEVDOC_LOCK_TOKEN:-}"
    if [[ "$tok" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [ "$(_devdoc_lock_field "$path" token)" = "$tok" ]; then
        DEVDOC_LOCK_OWNED=0; DEVDOC_LOCK_PATH="$path"
        return 0
    fi
    # The bound is ELAPSED time (#749 red-team: counting 0.2 s polls overshot
    # by about a quarter), capped by the run's shared deadline when one is set.
    _devdoc_lock_timeout
    bounded_now_us
    end=$(( BOUNDED_NOW_US + DEVDOC_LOCK_TIMEOUT_S * 1000000 ))
    bound="${DEVDOC_LOCK_TIMEOUT_S}s (DEVAGENT_DEVDOC_LOCK_TIMEOUT)"
    dl="${DEVAGENT_DEVDOC_LOCK_DEADLINE:-}"
    if [[ "$dl" =~ ^[0-9]{1,12}$ ]] && [ "$((10#$dl * 1000000))" -lt "$end" ]; then
        end=$((10#$dl * 1000000))
        bound="this run's shared lock deadline (DEVAGENT_DEVDOC_LOCK_TIMEOUT across all of its waits)"
    fi
    until mkdir "$path" 2>/dev/null; do
        bounded_now_us
        if [ "$BOUNDED_NOW_US" -ge "$end" ]; then
            if _devdoc_lock_holder "$path"; then
                info "devdoc lock $path is held by pid $_H_PID on $_H_HOST for $_H_ISSUE since $_H_START ($_H_CMD) - gave up after $bound. A killed run can leave it held. Only if no devagent run started at $_H_START is still running on $_H_HOST (check on that host, in that environment: the pid is that shell's own, not a Windows pid), remove it with: rm -f '$path/holder' && rmdir '$path' - then re-run $rerun"
            else
                info "devdoc lock $path is held (holder unknown: no readable record) - gave up after $bound. A killed run can leave it held, and a run that is just taking it has not written its record yet. Only if no devagent run is still running against this repository, remove it with: rm -f '$path/holder' && rmdir '$path' - then re-run $rerun"
            fi
            return 1
        fi
        if [ "$waited" -eq 0 ]; then
            if _devdoc_lock_holder "$path"; then
                info "waiting for devdoc lock $path (held by pid $_H_PID on $_H_HOST for $_H_ISSUE since $_H_START, $_H_CMD)"
            else
                info "waiting for devdoc lock $path (holder unknown)"
            fi
            waited=1
        fi
        sleep 0.2
    done
    tok="$$.$(date +%s).$RANDOM"
    printf 'token=%s\npid=%s\nhost=%s\nissue=%s\nstart=%s\ncmd=%s\n' \
        "$tok" "$$" "$(hostname 2>/dev/null || echo "${HOSTNAME:-unknown}")" "$issue" \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(_io_progname)" > "$path/holder"
    DEVDOC_LOCK_OWNED=1; DEVDOC_LOCK_PATH="$path"
    export DEVAGENT_DEVDOC_LOCK_TOKEN="$tok"
    return 0
}

# devdoc_lock_release — release a lock THIS process acquired: only when
# DEVDOC_LOCK_OWNED=1 and the record's token is ours. Idempotent; never
# fails (safe as the first command of an EXIT trap). Owner or not, it also
# removes the stderr file of a git call that a signal cut short (#1056).
devdoc_lock_release() {
    if [ -n "${_DEVDOC_ERRF:-}" ]; then
        rm -f -- "$_DEVDOC_ERRF" 2>/dev/null || true
        _DEVDOC_ERRF=""
    fi
    if [ "${DEVDOC_LOCK_OWNED:-0}" = 1 ] && [ -n "${DEVDOC_LOCK_PATH:-}" ] \
        && [ -n "${DEVAGENT_DEVDOC_LOCK_TOKEN:-}" ] \
        && [ "$(_devdoc_lock_field "$DEVDOC_LOCK_PATH" token)" = "$DEVAGENT_DEVDOC_LOCK_TOKEN" ]; then
        rm -f "$DEVDOC_LOCK_PATH/holder" 2>/dev/null || true
        rmdir "$DEVDOC_LOCK_PATH" 2>/dev/null || true
        unset DEVAGENT_DEVDOC_LOCK_TOKEN
        DEVDOC_LOCK_OWNED=0
    fi
    return 0
}

# devdoc_mid_merge <dir> — rc 0 when the repository holding <dir> is mid-merge
# (MERGE_HEAD present): a pathspec commit is refused there (exit 128), and a
# plain commit would conclude someone else's merge.
devdoc_mid_merge() {
    devdoc_git_ro -C "$1" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1
}

# devdoc_mid_operation <dir> — rc 0 when the repository holding <dir> is mid-merge,
# mid-rebase (rebase-merge/ or rebase-apply/), mid-cherry-pick or mid-revert, with
# DEVDOC_MID_OP = merge | rebase | cherry-pick | revert; rc 1 otherwise (#1148).
# shellcheck disable=SC2034  # DEVDOC_MID_OP is the return channel — read by _devdoc_sync_state
devdoc_mid_operation() {
    local d out=""
    DEVDOC_MID_OP=""
    if devdoc_mid_merge "$1"; then DEVDOC_MID_OP=merge; return 0; fi
    out="$(devdoc_git_ro -C "$1" rev-parse --path-format=absolute --git-path rebase-merge --git-path rebase-apply 2>/dev/null)" || out=""
    while IFS= read -r d; do
        if [ -n "$d" ] && [ -e "$d" ]; then DEVDOC_MID_OP=rebase; return 0; fi
    done <<< "$out"
    if devdoc_git_ro -C "$1" rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null 2>&1; then
        DEVDOC_MID_OP=cherry-pick; return 0
    fi
    if devdoc_git_ro -C "$1" rev-parse -q --verify REVERT_HEAD >/dev/null 2>&1; then
        DEVDOC_MID_OP=revert; return 0
    fi
    return 1
}

# ---------------------------------------------------------------------------
# #1056: the ONE devDoc add and commit, and its wait for git's own index.lock.
# Another git process (an IDE, another session) can hold .git/index.lock for a
# moment. An index-writing call that fails on it is repeated within a bound; no
# other failure is ever repeated, and nothing here removes an index.lock.
#   DEVAGENT_DEVDOC_INDEX_WAIT_MS  the bound in ms (default 3000; 0 = one attempt)
#   DEVAGENT_DEVDOC_INDEX_POLL_MS  the pause between attempts (default 200; a test seam)
# The bound is short because the caller holds the devDoc lock meanwhile. Its clock
# starts at the FIRST lock failure: slow git calls before that never spend it, so a
# non-zero bound always allows a retry. One clock covers one devdoc_commit_paths call
# (its add and commit), or one whole sync hold: a move that meets a lock after the
# hold's pre-check has spent the bound gets no retry.
# ---------------------------------------------------------------------------

# git's stderr under LC_ALL=C. `File exists` is required (a `Permission denied` on
# index.lock is nobody's lock); greedy, so an apostrophe in the path matches.
_DEVDOC_INDEX_LOCK_RE="'(.*index\.lock)': File exists"
# Plain assignments: an inherited _DEVDOC_ERRF must never name a file to delete.
_DEVDOC_ERRF=""
_DEVDOC_INDEX_END=""
DEVDOC_INDEX_LOCK=""
DEVDOC_COMMIT_AT=""
DEVDOC_COMMIT_WHY=""

# _devdoc_index_wait_start — read the knobs and arm a fresh clock (not started yet).
_devdoc_index_wait_start() {
    _devdoc_knob DEVAGENT_DEVDOC_INDEX_WAIT_MS 3000 milliseconds _DEVDOC_INDEX_WAIT_MS
    _devdoc_knob DEVAGENT_DEVDOC_INDEX_POLL_MS 200 milliseconds _DEVDOC_INDEX_POLL_MS
    _DEVDOC_INDEX_END=""
}

# _devdoc_index_wait [<message>] — sleep one poll, or what is left of the bound, rc 0;
# or rc 1 at once when the bound is 0 or spent. The first call starts the clock and
# prints <message>, if given.
_devdoc_index_wait() {
    local s ms
    [ "$_DEVDOC_INDEX_WAIT_MS" -gt 0 ] || return 1
    bounded_now_us
    if [ -z "$_DEVDOC_INDEX_END" ]; then
        [ -z "${1:-}" ] || info "$1"
        _DEVDOC_INDEX_END=$(( BOUNDED_NOW_US + _DEVDOC_INDEX_WAIT_MS * 1000 ))
    elif [ "$BOUNDED_NOW_US" -ge "$_DEVDOC_INDEX_END" ]; then
        return 1
    fi
    ms=$(( (_DEVDOC_INDEX_END - BOUNDED_NOW_US + 999) / 1000 ))
    [ "$ms" -le "$_DEVDOC_INDEX_POLL_MS" ] || ms="$_DEVDOC_INDEX_POLL_MS"
    printf -v s '%d.%03d' $((ms / 1000)) $((ms % 1000))
    sleep "$s"
}

# _devdoc_index_lock_in <stderr file> — rc 0 with DEVDOC_INDEX_LOCK=<path> when git
# failed because another process holds that index.lock; rc 1 otherwise.
_devdoc_index_lock_in() {
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        if [[ "$line" =~ $_DEVDOC_INDEX_LOCK_RE ]]; then
            DEVDOC_INDEX_LOCK="${BASH_REMATCH[1]}"
            return 0
        fi
    done <"$1"
    return 1
}

# _devdoc_index_run <git args…> — devdoc_git_index on the clock already armed.
_devdoc_index_run() {
    local rc=0
    DEVDOC_INDEX_LOCK=""
    if ! _DEVDOC_ERRF="$(mktemp 2>/dev/null)" || [ -z "$_DEVDOC_ERRF" ]; then
        _DEVDOC_ERRF=""                  # no place for its stderr: one plain attempt
        LC_ALL=C "$DEVAGENT_GIT" "$@" || rc=$?
        return "$rc"
    fi
    while :; do
        rc=0; DEVDOC_INDEX_LOCK=""
        # In the FOREGROUND, never $(…): a TERM sent to git's parent must reach this
        # shell and its traps, not a substitution's subshell.
        LC_ALL=C "$DEVAGENT_GIT" "$@" 2>"$_DEVDOC_ERRF" || rc=$?
        [ "$rc" -ne 0 ] || break
        _devdoc_index_lock_in "$_DEVDOC_ERRF" || break
        _devdoc_index_wait "waiting for $DEVDOC_INDEX_LOCK (held by another git process)" || break
    done
    [ ! -s "$_DEVDOC_ERRF" ] || cat -- "$_DEVDOC_ERRF" >&2 || true   # the last attempt's stderr
    rm -f -- "$_DEVDOC_ERRF" 2>/dev/null || true
    _DEVDOC_ERRF=""
    return "$rc"
}

# devdoc_git_index <git args…> — one INDEX-WRITING git call, repeated only while it
# fails on a held index.lock and the bound is not spent. git's exit code; its stdout
# passes through, and its stderr (English, LC_ALL=C) is the last attempt's.
# DEVDOC_INDEX_LOCK is the lock's path when the call failed on it, else empty. The
# caller's EXIT trap runs devdoc_lock_release, which removes the stderr file.
devdoc_git_index() {
    _devdoc_index_wait_start
    _devdoc_index_run "$@"
}

# _devdoc_commit_failed — DEVDOC_COMMIT_WHY for a failed step, DEVDOC_COMMIT_AT.
_devdoc_commit_failed() {
    DEVDOC_COMMIT_WHY="git $DEVDOC_COMMIT_AT failed"
    [ -z "$DEVDOC_INDEX_LOCK" ] || DEVDOC_COMMIT_WHY="$DEVDOC_COMMIT_WHY (another git process still holds $DEVDOC_INDEX_LOCK after $_DEVDOC_INDEX_WAIT_MS ms; do not remove it while a git process is running; re-run when it is done)"
}

# devdoc_commit_paths <dir> [--as-devagent] [--no-add] <git commit option>… -- <pathspec>…
# — THE devDoc commit: a status probe, the mid-merge check, a pathspec add -A and a
# pathspec commit, run as `git -C <dir>`. --as-devagent commits as devagent@local;
# --no-add skips the add (a tracked file whose failed commit must stay unstaged); the
# other options go to `git commit`. A word equal to `--` or to one of the two flags is
# read as that, also where it is an option's value: pass no such subject.
#   rc 0  committed
#   rc 1  failed (a failing `git status` included: never "nothing to commit")
#   rc 2  nothing to commit
#   rc 3  mid-merge, nothing staged
# DEVDOC_COMMIT_AT is the last git step started (status, add, commit), set before the
# step and NOT cleared on return; DEVDOC_COMMIT_WHY is the reason for rc 1, 2 and 3;
# DEVDOC_INDEX_LOCK is the held index.lock's path when that is why it failed, else empty.
# With no pathspec it runs no git command: such a commit would take the files other
# sessions staged. Takes no devDoc lock, sets no trap, never dies: the caller holds the
# lock and decides what each code means (any other code is a failure).
# shellcheck disable=SC2034  # DEVDOC_COMMIT_WHY is a return channel, read by the callers
devdoc_commit_paths() {
    local dir="${1:-}" add=1 st
    local -a id=() opts=()
    DEVDOC_COMMIT_AT=""; DEVDOC_COMMIT_WHY=""; DEVDOC_INDEX_LOCK=""
    [ "$#" -eq 0 ] || shift
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
        case "$1" in
            --as-devagent) id=(-c user.email=devagent@local -c user.name=devagent) ;;
            --no-add) add=0 ;;
            *) opts+=("$1") ;;
        esac
        shift
    done
    if [ "$#" -lt 2 ]; then DEVDOC_COMMIT_WHY="no pathspec given"; return 1; fi
    shift
    DEVDOC_COMMIT_AT=status
    st="$(devdoc_git_ro -C "$dir" status --porcelain -- "$@")" || { _devdoc_commit_failed; return 1; }
    if [ -z "$st" ]; then
        DEVDOC_COMMIT_WHY="nothing to commit (git status lists no change; is the path ignored?)"
        return 2
    fi
    if devdoc_mid_merge "$dir"; then DEVDOC_COMMIT_WHY="mid-merge (MERGE_HEAD present)"; return 3; fi
    _devdoc_index_wait_start             # one clock for the add and the commit
    if [ "$add" -eq 1 ]; then
        DEVDOC_COMMIT_AT=add
        _devdoc_index_run -C "$dir" add -A -- "$@" || { _devdoc_commit_failed; return 1; }
    fi
    DEVDOC_COMMIT_AT=commit
    _devdoc_index_run -C "$dir" "${id[@]}" commit "${opts[@]}" -- "$@" \
        || { _devdoc_commit_failed; return 1; }
    return 0
}

# ---------------------------------------------------------------------------
# #1055: the best-effort commit of ONE devDoc folder — filing commits
# Captures/<slug>/, ship commits the issue folder. This is a POLICY layer (the
# in-git check, the lock, the mid-operation and detached checks) over
# devdoc_commit_paths (#1056), which probes, adds and commits: no commit options,
# never a die.
# ---------------------------------------------------------------------------

# _devdoc_commit_warn <dir> <subject> <reason> <remedy kind> — the ONE warning
# line: `devdoc commit of <dir> skipped - <reason>; <remedy>`. Kinds: hand (the
# hand command), op:<op> (finish or abort it first), detached, repo (no git
# command: `-C <dir>` would run in the wrong repository).
_devdoc_commit_warn() {
    local dir="$1" subject="$2" reason="$3" kind="$4" cmd remedy
    cmd="git -C ${dir@Q} add -A -- . && git -C ${dir@Q} commit -m ${subject@Q} -- ."
    case "$kind" in
        op:*)     remedy="finish or abort the ${kind#op:}, then: $cmd" ;;
        detached) remedy="check out a branch, then: $cmd" ;;
        repo)     remedy="commit it from the devDoc repository by hand" ;;
        *)        remedy="commit it by hand: $cmd" ;;
    esac
    warn "devdoc commit of $dir skipped - $reason; $remedy"
}

# devdoc_commit_dir <devdoc_dir> <dir> <holder issue|-> <subject> — BEST EFFORT:
# commit <dir> alone (a `:(top,literal)` pathspec add and commit) in the
# repository holding <devdoc_dir>, under the devDoc lock, as devagent with no
# sign-off. rc 0: committed, nothing to commit, or devDoc outside git (silent,
# no lock). rc 1: not committed, exactly one warning printed. A wait for a held
# index.lock adds one info line, and one more (with git's own stderr) when it stays
# held. Never dies, never prints to stdout, never pushes, never removes a lock it
# did not take.
# Callers run it as `devdoc_commit_dir … || true` (errexit is then off inside,
# so every git status is tested explicitly).
devdoc_commit_dir() {
    local devdoc_dir="$1" dir="$2" holder="${3:--}" subject="$4" rc=0 crc=0 top="" rel=""
    devdoc_in_git "$devdoc_dir" >/dev/null || rc=$?
    case "$rc" in
        0) ;;
        1) return 0 ;;
        *) _devdoc_commit_warn "$dir" "$subject" \
               "cannot determine the devdoc repository: a .git entry exists but git rev-parse failed" repo
           return 1 ;;
    esac
    if ! top="$(devdoc_repo_top "$devdoc_dir")" || ! rel="$(devdoc_rel "$top" "$dir")" || [ "$rel" = . ]; then
        _devdoc_commit_warn "$dir" "$subject" "not inside the git repository holding $devdoc_dir" repo
        return 1
    fi
    (
        spec=":(top,literal)$rel"
        trap devdoc_lock_release EXIT
        _skip() { _devdoc_commit_warn "$dir" "$subject" "$1" "$2"; exit 1; }
        # A step's best-effort tail waits briefly (an explicit env value wins;
        # a run's shared deadline still caps it inside devdoc_lock_acquire).
        lrc=0
        DEVAGENT_DEVDOC_LOCK_TIMEOUT="${DEVAGENT_DEVDOC_LOCK_TIMEOUT:-10}" \
            devdoc_lock_acquire "$devdoc_dir" "$holder" "the commit command in the warning below" || lrc=$?
        case "$lrc" in
            0) ;;
            1) _skip "devdoc lock timeout" hand ;;
            *) _skip "devdoc lock location cannot be determined" hand ;;
        esac
        ! devdoc_mid_operation "$top" || _skip "devdoc repository mid-$DEVDOC_MID_OP" "op:$DEVDOC_MID_OP"
        devdoc_git_ro -C "$top" symbolic-ref -q HEAD >/dev/null 2>&1 || _skip "devdoc repository HEAD is detached" detached
        devdoc_commit_paths "$top" --as-devagent -q -m "$subject" -- "$spec" >&2 || crc=$?
        # git's own text, replayed above, says to remove the lock file: say when not to.
        [ -z "$DEVDOC_INDEX_LOCK" ] || info "$DEVDOC_COMMIT_WHY"
        case "$crc" in
            0|2) exit 0 ;;
            3) _skip "devdoc repository mid-merge" op:merge ;;   # it began after the check above
            *) _skip "git $DEVDOC_COMMIT_AT failed" hand ;;
        esac
    )
}

# ---------------------------------------------------------------------------
# #1148: the devDoc sync with origin (cleanup step 24; spec §3.3). Once per close
# it brings origin's branch of the local branch's name in and pushes, without
# rewriting a commit or losing a local change, and never touching the network
# under the devDoc lock:
#   1. unlocked: the state checks, then the ask and the fetch (upstream_branch_tip,
#      bounded by what is left of the budget);
#   2. one short hold of the devDoc lock: a re-check, the HEAD read, a diverged
#      branch merged with merge-tree + commit-tree, and the move (merge --ff-only);
#   3. unlocked: the push.
# Every function here is a SETTER-GLOBAL: call it bare, never as $(...) (register
# Issue-282). devdoc_sync never dies or exits: cleanup's outcome does not change.
# ---------------------------------------------------------------------------

# devdoc_sync_repo <dir> — rc 0 when <dir> is in a git repository that has an
# `origin`; DEVDOC_SYNC_TOP is that repository's canonical toplevel (empty outside
# git). THE scope predicate of the sync and of status's not-pushed line.
devdoc_sync_repo() {
    local t
    DEVDOC_SYNC_TOP=""
    t="$(devdoc_repo_top "$1")" || return 1
    DEVDOC_SYNC_TOP="$t"
    upstream_remote_configured "$t" origin
}

# devdoc_unpushed_text <top> <branch> — DEVDOC_UNPUSHED_TEXT from local refs only:
#   rc 0  "<N> commits not on origin/<b>, oldest <author date>"
#   rc 0  "branch <b> is not on origin"                 (no tracking ref)
#   rc 1  "0 commits not on origin/<b>"
#   rc 2  "commits not on origin/<b> could not be counted"
# The date is the oldest commit's author date in its own zone (%Y-%m-%d %H:%M %z).
devdoc_unpushed_text() {
    local top="$1" b="$2" n=0 out="" rc=0 at ad min="" oldest=""
    DEVDOC_UNPUSHED_TEXT=""
    if ! "$DEVAGENT_GIT" -C "$top" rev-parse -q --verify "refs/remotes/origin/$b^{commit}" >/dev/null 2>&1; then
        DEVDOC_UNPUSHED_TEXT="branch $b is not on origin"
        return 0
    fi
    # One walk: the count is the number of commits the log prints.
    out="$("$DEVAGENT_GIT" -C "$top" log --format='%at %ad' --date=format:'%Y-%m-%d %H:%M %z' \
        "refs/remotes/origin/$b..refs/heads/$b" 2>/dev/null)" || rc=$?
    if [ "$rc" -ne 0 ]; then
        DEVDOC_UNPUSHED_TEXT="commits not on origin/$b could not be counted"
        return 2
    fi
    while read -r at ad; do
        [[ "$at" =~ ^[0-9]+$ ]] || continue
        n=$((n + 1))
        if [ -z "$min" ] || [ "$at" -lt "$min" ]; then min="$at"; oldest="$ad"; fi
    done <<< "$out"
    if [ "$n" -eq 0 ]; then
        DEVDOC_UNPUSHED_TEXT="0 commits not on origin/$b"
        return 1
    fi
    DEVDOC_UNPUSHED_TEXT="$n commits not on origin/$b, oldest $oldest"
}

# _devdoc_sync_state <top> — read the branch into _DS_BRANCH (refs/heads/ stripped by
# hand, never --short: a tag named like the branch makes --short say heads/<b>; empty
# when detached; _DS_DETACHED=1 then). rc 1 after a refusal (_ds_set) when the
# repository cannot sync: mid-operation first, then detached, then git-failed. So a
# mid-merge on a branch keeps its branch in the line, and a stopped rebase shows
# (detached HEAD).
_devdoc_sync_state() {
    local top="$1" ref="" rc=0
    _DS_BRANCH=""; _DS_DETACHED=0
    ref="$("$DEVAGENT_GIT" -C "$top" symbolic-ref -q HEAD 2>/dev/null)" || rc=$?
    case "$rc:$ref" in
        0:refs/heads/?*) _DS_BRANCH="${ref#refs/heads/}" ;;
        1:*) _DS_DETACHED=1 ;;
    esac
    if devdoc_mid_operation "$top"; then
        _ds_set refused "mid-$DEVDOC_MID_OP" "the repository is mid-$DEVDOC_MID_OP" \
            "Finish the $DEVDOC_MID_OP by hand, or let the session that started it finish; the next close retries."
        return 1
    elif [ "$rc" -eq 1 ]; then
        _ds_set refused detached "HEAD is detached" "Check out the devDoc branch; the next close retries."
        return 1
    elif [ -z "$_DS_BRANCH" ]; then
        _ds_set refused git-failed "git symbolic-ref exited $rc"
        return 1
    fi
    return 0
}

# _devdoc_sync_track <top> <branch> <sha> — move refs/remotes/origin/<branch> FORWARD
# to <sha> (what origin is now known to hold): only when it is absent or an ancestor
# of <sha>, compare-and-swap against the value read. A failed swap is ignored (a
# concurrent fetch wrote a newer value). Never a network call.
_devdoc_sync_track() {
    local top="$1" b="$2" sha="$3" cur=""
    cur="$("$DEVAGENT_GIT" -C "$top" rev-parse -q --verify "refs/remotes/origin/$b" 2>/dev/null)" || cur=""
    [ "$cur" != "$sha" ] || return 0
    if [ -z "$cur" ] || "$DEVAGENT_GIT" -C "$top" merge-base --is-ancestor "$cur" "$sha" 2>/dev/null; then
        "$DEVAGENT_GIT" -C "$top" update-ref "refs/remotes/origin/$b" "$sha" "$cur" 2>/dev/null || true
    fi
    return 0
}

# _ds_set <outcome> <token> <reason> [<next>] — record why the sync warns (each call
# replaces the last). <next> defaults to "The next close retries."
_ds_set() {
    DEVDOC_SYNC_OUTCOME="$1"; DEVDOC_SYNC_REASON="$2"; _DS_WHY="$3"; _DS_NEXT="${4:-The next close retries.}"
}

# _ds_git_failed <sub> <rc> [<stderr file>] — the git-failed reason: `git <sub>
# exited <rc>`, plus the first fatal:/error: line of <stderr file>, else its first
# line not starting `To `.
_ds_git_failed() {
    local detail="" line first=""
    if [ -n "${3:-}" ] && [ -s "$3" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            case "$line" in
                fatal:*|error:*) detail="$line"; break ;;
                "To "*|"") ;;
                *) [ -n "$first" ] || first="$line" ;;
            esac
        done < "$3"
        [ -n "$detail" ] || detail="$first"
    fi
    _ds_cap "$detail"
    _ds_set refused git-failed "git $1 exited $2${_DS_CAPPED:+: $_DS_CAPPED}"
}

# _ds_cap <text> — _DS_CAPPED is <text> cut to 240 characters (each field of the
# WARNING line is capped, not the whole line).
_ds_cap() {
    _DS_CAPPED="$1"
    [ "${#_DS_CAPPED}" -le 240 ] || _DS_CAPPED="${_DS_CAPPED:0:237}..."
}

# _devdoc_sync_entry <top> <H> <T> <conflicted|clean> — merge by entry (#1365) what git
# merged as text: the eligible paths (_DSE_ENTRY_PATH_RE) changed on both sides of a
# single-base merge, through devdoc-merge.py, into a tree built in a temporary index
# under _DS_TMPD. Nothing is written but _DS_TMPD and git objects. Reads MF_* (after
# merge_forward_merge) and DEVDOC_SYNC_BRANCH. A SETTER-GLOBAL: call it bare.
# A path absent on either side or from git's merged tree is left to git. A path git
# merged cleanly keeps git's blob unless git's text is defective (devdoc-merge.py
# --same: an issue on two rows, or rows, values or parents other than the entry
# merge's), so a clean merge that kept both sides' moves stands.
#   conflicted  every MF_CONFLICTED path is an eligible text conflict that the merge
#               rewrites; a refusal on a path git merged cleanly keeps git's blob for
#               it (one info line), and only a conflicted path can be the refusal
#   clean       only the WBS.md files; a refusal keeps git's whole tree (one info line
#               naming the file), and a failure keeps it with a warning (_DS_EWARN,
#               for the sync line)
#   rc 0  _DS_ETREE (the merged tree) and _DS_EPATHS (sorted: the paths whose blob
#         differs from git's merge)
#   rc 1  conflicted only: a refusal, recorded with _ds_set (conflict, or git-failed)
#   rc 2  not eligible, or nothing differs from git's merge (the sync goes on as before)
#   rc 3  clean only: the entry merge would refuse, or failed; nothing is recorded
_devdoc_sync_entry() {
    local top="$1" H="$2" T="$3" emode="$4" b="$DEVDOC_SYNC_BRANCH" re p q base="" rc=0 i=0
    local merger="${DEVAGENT_DEVDOC_MERGE:-$_DEVDOC_LIB/devdoc-merge.py}" e="$_DS_TMPD/e" layers_read=0 why
    # Each merger call is bounded (timeout is on PATH: the sync checks it first). A real
    # devDoc merge takes well under a second (the replay's 62 merges), and the hold also
    # runs the git calls and the register checks (about 10 s for 14 projects in Git
    # Bash), so 10 s a call keeps a hold with a re-run under the 60 s another session
    # waits for the lock. DEVAGENT_DEVDOC_MERGE_SECS is a test seam, as is
    # DEVAGENT_DEVDOC_MERGE.
    local secs="${DEVAGENT_DEVDOC_MERGE_SECS:-10}"
    local -a bases=() ch=() eset=() E=() lines=()
    local -A conf=() inh=() layer=() sb=() so=() st=() fmode=() moid=() noid=() ix=() stands=()
    [[ $secs =~ ^[1-9][0-9]?$ ]] || secs=10
    _DS_ETREE=""; _DS_EPATHS=()
    re="$_DSE_ENTRY_PATH_RE"; [ "$emode" = conflicted ] || re='^([^/]+/)?WBS\.md$'
    # 1. In conflicted mode only eligible text conflicts; one merge base.
    if [ "$emode" = conflicted ]; then
        for p in "${MF_CONFLICTED[@]}"; do
            [[ $p =~ $re && $p != *[$'\t\n']* ]] && [ "${MF_CONFLICT[$p]:-}" = text ] && _dse_kind_ok "$top" "$p" || return 2
            conf[$p]=1
        done
    fi
    mkdir -p "$e" 2>/dev/null || { _dse_failed "a temporary directory could not be created"; return; }
    "$DEVAGENT_GIT" -C "$top" merge-base --all "$H" "$T" >"$e/bases" 2>"$_DS_ERR" || { _dse_git merge-base $?; return; }
    mapfile -t bases <"$e/bases"
    [ "${#bases[@]}" -eq 1 ] || return 2
    base="${bases[0]}"
    # 2. The eligible paths changed on both sides (-z: no C-quoting, Issue-590).
    "$DEVAGENT_GIT" -C "$top" diff --name-only --no-renames -z "$base" "$H" >"$e/dh" 2>"$_DS_ERR" || { _dse_git diff $?; return; }
    "$DEVAGENT_GIT" -C "$top" diff --name-only --no-renames -z "$base" "$T" >"$e/dt" 2>"$_DS_ERR" || { _dse_git diff $?; return; }
    mapfile -d '' -t ch <"$e/dh"
    for p in "${ch[@]}"; do [[ ! $p =~ $re || $p == *[$'\t\n']* ]] || inh[$p]=1; done   # a TAB or newline cannot go in the manifest
    mapfile -d '' -t ch <"$e/dt"
    for p in "${ch[@]}"; do
        [ -n "${inh[$p]+x}" ] && _dse_kind_ok "$top" "$p" && eset+=("$p")
    done
    [ "${#eset[@]}" -gt 0 ] || return 2
    # 3. Each side's blob (presence read with ls-tree: a failed read is never "absent").
    #    A path absent on either side, or absent from git's merged tree (a rename git
    #    followed), is left to git's result: writing it back would add a stray file.
    for p in "${eset[@]}"; do
        _dse_sides "$top" "$base" "$H" "$T" "$p" || return
        if [ "${so[$p]}" = - ] || [ "${st[$p]}" = - ] || [ -z "${moid[$p]}" ]; then continue; fi
        E+=("$p")
    done
    eset=("${E[@]}"); E=()
    for p in "${!conf[@]}"; do
        for q in "${eset[@]}"; do [ "$q" != "$p" ] || continue 2; done
        return 2                                     # a conflicted path the merge would not rewrite
    done
    [ "${#eset[@]}" -gt 0 ] || return 2
    # 4. The merger, again after each refusal on a path git merged cleanly (it stops at
    #    its first refusal): that path keeps git's blob, and the rest are merged again.
    while :; do
        _dse_manifest "$top" "$base" "$H" "$T" || return
        rc=0
        timeout "$secs" python3 -I -X utf8 "$merger" "$e/manifest" "origin/$b" "${POTHOLES_CITE_TAIL_RE:-}" \
            >"$e/out" 2>"$e/err" </dev/null || rc=$?
        [ "$rc" -ne 0 ] || break
        lines=(); [ "$rc" -ne 1 ] || mapfile -t lines <"$e/out"
        q=""
        if [ "${#lines[@]}" -eq 1 ] && [ -n "${lines[0]}" ]; then
            for p in "${eset[@]}"; do
                case "${lines[0]}" in "$p: "*) [ "${#p}" -le "${#q}" ] || q="$p" ;; esac
            done
        fi
        if [ -z "$q" ]; then _dse_why "$rc"; _dse_failed "$why" "$e/err"; return; fi
        if [ -n "${conf[$q]+x}" ]; then _dse_refuse "${lines[0]}"; return 1; fi
        _dse_kept "$q" "${lines[0]}"
        [ "$emode" = conflicted ] || return 3
        for p in "${eset[@]}"; do [ "$p" = "$q" ] || E+=("$p"); done
        eset=("${E[@]}"); E=()
    done
    # 5. A path git merged cleanly keeps git's blob unless git's text is defective: the
    #    merger's own readers (--same) find an issue on two rows in it, or rows, values or
    #    parents (entries, for the other kinds) other than the entry merge computed.
    : >"$e/same" || { _dse_failed "the comparison list could not be written"; return; }
    for p in "${eset[@]}"; do
        [ -z "${conf[$p]+x}" ] || continue
        "$DEVAGENT_GIT" -C "$top" cat-file blob "${moid[$p]}" >"$e/${ix[$p]}.g" 2>"$_DS_ERR" || { _dse_git cat-file $?; return; }
        _dse_kind "$p"
        printf '%s\t%s\t%s\t%s\n' "$_DSE_K" "$p" "${ix[$p]}.g" "${ix[$p]}.m" >>"$e/same"
    done
    if [ -s "$e/same" ]; then
        rc=0
        timeout "$secs" python3 -I -X utf8 "$merger" --same "$e/same" >"$e/out" 2>"$e/err" </dev/null || rc=$?
        if [ "$rc" -ne 0 ]; then _dse_why "$rc"; _dse_failed "$why" "$e/err"; return; fi
        mapfile -t lines <"$e/out"
        for p in "${lines[@]}"; do stands[$p]=1; done
        for p in "${eset[@]}"; do [ -n "${stands[$p]+x}" ] || E+=("$p"); done
        eset=("${E[@]}"); E=()
    fi
    # 6. Each merged register passes potholes_file_check, adding no violation (Issue-915).
    for p in "${eset[@]}"; do
        _dse_kind "$p"
        if [ "$_DSE_K" = potholes ] && ! _dse_register "$p"; then
            if [ -n "${conf[$p]+x}" ]; then _dse_refuse "$_DSE_WHY"; return 1; fi
            _dse_kept "$p" "$_DSE_WHY"; continue     # merged cleanly by git: git's blob stays
        fi
        E+=("$p")
    done
    eset=("${E[@]}"); E=()
    # 7. The merged bytes into the object store, unfiltered (CRLF kept, U5).
    for p in "${eset[@]}"; do
        rc=0
        noid[$p]="$("$DEVAGENT_GIT" -C "$top" hash-object -w --no-filters --stdin <"$e/${ix[$p]}.m" 2>"$_DS_ERR")" || rc=$?
        if [ "$rc" -ne 0 ] || [ -z "${noid[$p]}" ]; then _dse_git hash-object "$rc"; return; fi
        [ "${noid[$p]}" = "${moid[$p]}" ] || E+=("$p")
    done
    [ "${#E[@]}" -gt 0 ] || return 2                 # byte-identical to git's merge
    # 8. git's merged tree with those blobs replaced, in a temporary index (U1). The list
    #    is NUL-terminated (-z): a path that starts with a double quote is not C-quoting.
    GIT_INDEX_FILE="$e/index" "$DEVAGENT_GIT" -C "$top" read-tree "$MF_MTREE" 2>"$_DS_ERR" \
        || { _dse_git read-tree $?; return; }
    for p in "${E[@]}"; do printf '%s %s\t%s\0' "${fmode[$p]}" "${noid[$p]}" "$p"; done >"$e/info" \
        || { _dse_failed "the index list could not be written"; return; }
    GIT_INDEX_FILE="$e/index" "$DEVAGENT_GIT" -C "$top" update-index -z --index-info <"$e/info" 2>"$_DS_ERR" \
        || { _dse_git update-index $?; return; }
    rc=0; _DS_ETREE="$(GIT_INDEX_FILE="$e/index" "$DEVAGENT_GIT" -C "$top" write-tree 2>"$_DS_ERR")" || rc=$?
    if [ "$rc" -ne 0 ] || [ -z "$_DS_ETREE" ]; then _DS_ETREE=""; _dse_git write-tree "$rc"; return; fi
    mapfile -t _DS_EPATHS < <(printf '%s\n' "${E[@]}" | LC_ALL=C sort)
    return 0
}

# _dse_kind_ok <top> <path> — rc 0 when the merger may take <path>: a register only
# when potholes.sh is loaded (cleanup has it) and the resolved layer paths of the
# configured projects ([project.<p>.paths].potholes, potholes_workflow, else
# [paths].potholes_workflow) name it as one layer. Fills _devdoc_sync_entry's layer[]
# once (its local layers_read 0 -> 1); each project's lookup runs in its own subshell
# (a failed lookup dies there). Caller locals: reads and writes layer[], layers_read.
_dse_kind_ok() {
    _dse_kind "$2"; [ "$_DSE_K" = potholes ] || return 0
    declare -F potholes_file_check >/dev/null && declare -F potholes_workflow_path >/dev/null \
        && declare -F config_list_projects >/dev/null || return 1
    if [ "$layers_read" -eq 0 ]; then
        layers_read=1
        local pr out wf pp rel l f
        while IFS= read -r pr; do
            pr="${pr%$'\r'}"; [ -n "$pr" ] || continue
            out="$( { potholes_workflow_path "$pr" && potholes_project_path "$pr"; } 2>/dev/null )" || continue
            { IFS= read -r wf; IFS= read -r pp; } <<<"$out"
            for l in workflow project; do
                if [ "$l" = workflow ]; then f="$wf"; else f="$pp"; fi
                [ -n "$f" ] || continue
                rel="$(devdoc_rel "$1" "$f")" || continue
                if [ -n "${layer[$rel]+x}" ] && [ "${layer[$rel]}" != "$l" ]; then layer[$rel]=both; else layer[$rel]="$l"; fi
            done
        done < <(config_list_projects 2>/dev/null)
    fi
    case "${layer[$2]:-}" in workflow|project) return 0 ;; esac
    return 1
}

# _dse_kind <path> — _DSE_K: the merger's kind (wbs, ownership, potholes) of a
# _DSE_ENTRY_PATH_RE path. Caller locals: none.
_dse_kind() {
    case "$1" in
        WBS.md|*/WBS.md) _DSE_K=wbs ;;
        WBS-ownership.jsonl|*/WBS-ownership.jsonl) _DSE_K=ownership ;;
        *) _DSE_K=potholes ;;
    esac
}

# _dse_entry <top> <rev> <path> — rc 0: <path> is a file in <rev> (_DSE_M its mode,
# _DSE_O its object id); rc 1: it is not; rc 2: ls-tree failed (_DSE_RC). Caller
# locals: none (it uses the sync's _DS_LIST and _DS_ERR).
_dse_entry() {
    local rec="" info ty
    _DSE_M=""; _DSE_O=""; _DSE_RC=0
    "$DEVAGENT_GIT" --literal-pathspecs -C "$1" ls-tree -z "$2" -- "$3" >"$_DS_LIST" 2>"$_DS_ERR" || { _DSE_RC=$?; return 2; }
    IFS= read -r -d '' rec <"$_DS_LIST" || [ -n "$rec" ] || return 1
    info="${rec%%$'\t'*}"
    read -r _DSE_M ty _DSE_O <<<"$info"
    if [ "$ty" != blob ] || [ "${rec#*$'\t'}" != "$3" ]; then _DSE_M=""; _DSE_O=""; return 1; fi
    return 0
}

# _dse_sides <top> <base> <H> <T> <path> — <path>'s three sides into _DS_TMPD/e/<n>.b .o .t
# (sb so st: the manifest field, or - when absent), its mode (H's, else T's) and the id
# of git's merged blob (moid, empty when absent). Returns as _dse_git on a failed call.
# Caller locals (_devdoc_sync_entry's): reads e; reads and writes i, ix[], sb[], so[],
# st[], fmode[], moid[].
_dse_sides() {
    local top="$1" p="$5" s f k r erc
    [ -z "${ix[$p]+x}" ] || return 0
    i=$((i + 1)); ix[$p]="$i"
    for s in "b:$2" "o:$3" "t:$4" "m:$MF_MTREE"; do
        k="${s%%:*}"; r="${s#*:}"
        erc=0; _dse_entry "$top" "$r" "$p" || erc=$?
        case "$erc" in
            0) ;;
            1) case "$k" in b) sb[$p]=- ;; o) so[$p]=- ;; t) st[$p]=- ;; m) moid[$p]="" ;; esac; continue ;;
            *) _dse_git ls-tree "$_DSE_RC"; return ;;
        esac
        case "$k" in
            m) moid[$p]="$_DSE_O"; continue ;;
            o) fmode[$p]="$_DSE_M" ;;
            t) [ -n "${fmode[$p]:-}" ] || fmode[$p]="$_DSE_M" ;;
        esac
        f="$i.$k"
        "$DEVAGENT_GIT" -C "$top" cat-file blob "$_DSE_O" >"$e/$f" 2>"$_DS_ERR" || { _dse_git cat-file $?; return; }
        case "$k" in b) sb[$p]="$f" ;; o) so[$p]="$f" ;; t) st[$p]="$f" ;; esac
    done
    return 0
}

# _dse_manifest <top> <base> <H> <T> — _DS_TMPD/e/manifest eset[], each blob named
# relative to the manifest's directory; an ownership file whose WBS.md is not in the
# set gets a wbs-context line holding git's merged WBS.md (- when git's tree has none).
# Caller locals: reads e, eset[], ix[], sb[], so[], st[], moid[] (and, through
# _dse_sides, writes i and the per-path arrays for that WBS.md).
_dse_manifest() {
    local p k w n c
    local -A has=()
    for p in "${eset[@]}"; do has[$p]=1; done
    : >"$e/manifest" || { _dse_failed "the manifest could not be written"; return; }
    for p in "${eset[@]}"; do
        n="${ix[$p]}"; _dse_kind "$p"; k="$_DSE_K"
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$k" "$p" "${sb[$p]}" "${so[$p]}" "${st[$p]}" "$n.m" >>"$e/manifest"
        [ "$k" = ownership ] || continue
        case "$p" in */*) w="${p%/*}/WBS.md" ;; *) w=WBS.md ;; esac
        [ -z "${has[$w]+x}" ] || continue
        _dse_sides "$1" "$2" "$3" "$4" "$w" || return
        c=-
        if [ -n "${moid[$w]}" ]; then
            c="${ix[$w]}.c"
            "$DEVAGENT_GIT" -C "$1" cat-file blob "${moid[$w]}" >"$e/$c" 2>"$_DS_ERR" || { _dse_git cat-file $?; return; }
        fi
        printf 'wbs-context\t%s\t%s\t%s\t%s\t%s\n' "$w" "${sb[$w]}" "${so[$w]}" "${st[$w]}" "$c" >>"$e/manifest"
    done
    return 0
}

# _dse_register <path> — rc 0 when the merged register adds no potholes_file_check
# violation: per reason (line number stripped), the merged file has at most as many
# as the sides allow (the most of ours, theirs, and ours + theirs - base). rc 1:
# _DSE_WHY is the refusal (an added violation, or the check could not run: its rc 2).
# Caller locals: reads e, layer[], ix[], sb[], so[], st[].
_dse_register() {
    local p="$1" lay="${layer[$1]}" s f r l vrc
    local -A c=()
    _DSE_WHY=""
    for s in m b o t; do
        case "$s" in b) f="${sb[$p]}" ;; o) f="${so[$p]}" ;; t) f="${st[$p]}" ;; *) f="${ix[$p]}.m" ;; esac
        [ "$f" != - ] || continue
        vrc=0; potholes_file_check "$lay" "$e/$f" "$p" >/dev/null 2>"$e/v" || vrc=$?
        if [ "$vrc" -gt 1 ]; then
            _DSE_WHY="$p: the register check could not run (potholes_file_check exited $vrc)"
            return 1
        fi
        [ "$s" != m ] || [ -s "$e/v" ] || return 0   # the merged register has no violation
        while IFS= read -r l || [ -n "$l" ]; do
            r="${l#"$p":}"; r="${r#*: }"
            c[$s:$r]=$(( ${c[$s:$r]:-0} + 1 ))
        done <"$e/v"
    done
    for r in "${!c[@]}"; do
        [[ $r == m:* ]] || continue
        r="${r#m:}"
        l=$(( ${c[o:$r]:-0} + ${c[t:$r]:-0} - ${c[b:$r]:-0} ))
        [ "$l" -ge "${c[o:$r]:-0}" ] || l="${c[o:$r]:-0}"
        [ "$l" -ge "${c[t:$r]:-0}" ] || l="${c[t:$r]:-0}"
        if [ "${c[m:$r]}" -gt "$l" ]; then
            _DSE_WHY="$p: the merged register would add the violation: $r"
            return 1
        fi
    done
    return 0
}

# _dse_refuse <detail> — the conflict refusal naming the file, the entry and the key,
# with today's hand-merge remedy. Caller locals: reads b, top.
_dse_refuse() {
    _ds_cap "$1"
    _ds_set refused conflict "merging origin/$b conflicts in $_DS_CAPPED" \
        "Merge origin/$b into $b by hand in $top; the next close pushes the result."
}

# _dse_failed <what> [<stderr file>] — the merger (or its setup) failed. <what> is
# followed by the first non-empty line of <stderr file> (a Python traceback's last
# one), capped as _ds_git_failed caps git's. Conflicted mode refuses (conflict),
# naming the conflicted paths, with the hand-merge remedy, or for a timeout (<what>
# from _dse_why) the next close's retry; clean mode keeps git's tree and warns.
# Caller locals: reads emode, eset[], b, top.
_dse_failed() {
    local what="$1" line first="" last="" next
    if [ -n "${2:-}" ] && [ -s "$2" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"; [ -n "$line" ] || continue
            [ -n "$first" ] || first="$line"
            last="$line"
        done <"$2"
        case "$first" in Traceback*) first="$last" ;; esac
        if [ -n "$first" ]; then _ds_cap "$first"; what="$what: $_DS_CAPPED"; fi
    fi
    if [ "$emode" = conflicted ]; then
        _ds_paths "${MF_CONFLICTED[@]}"
        next="Merge origin/$b into $b by hand in $top; the next close pushes the result."
        case "$what" in
            "timed out after "*)    # transient: the next close runs the entry merge again
                next="The next close tries the merge by entry again; if it times out again,"
                next+=" merge origin/$b into $b by hand in $top." ;;
        esac
        _ds_set refused conflict "merging origin/$b conflicts in $_DS_PATHS: the entry merge failed ($what)" \
            "$next"
        return 1
    fi
    if [ "${#eset[@]}" -gt 0 ]; then _ds_paths "${eset[@]}"; else _DS_PATHS=WBS.md; fi
    _DS_EWARN="the entry merge of $_DS_PATHS failed ($what), so git's own merge was kept"
    return 3
}

# _dse_why <rc> — the caller's why: a merger call's exit, `exit <rc>`, or `timed out
# after <secs> s` when timeout stopped it. Caller locals: reads secs; writes why.
_dse_why() {
    case "$1" in
        124|137) why="timed out after $secs s" ;;
        *) why="exit $1" ;;
    esac
}

# _dse_kept <path> <refusal> — one info line for a path git merged cleanly whose entry
# merge refused (<refusal> is `<path>: <detail>`): git's blob stays. Control
# characters are shown as ?, as on the sync line. Caller locals: reads b, top.
_dse_kept() {
    local m
    _ds_cap "${2#"$1: "}"
    m="devDoc sync for $top ($b): the entry merge of $1 refused ($_DS_CAPPED), so git's own merge of it was kept."
    info "${m//[[:cntrl:]]/?}"
}

# _dse_git <sub> <rc> — a failed git call: git-failed in conflicted mode, as the rest of
# the sync reports one; in clean mode git's tree is kept and the sync line warns.
# Caller locals: reads emode (and, through _dse_failed, eset[], b, top).
_dse_git() {
    if [ "$emode" = conflicted ]; then
        _ds_git_failed "$1" "$2" "$_DS_ERR"
        return 1
    fi
    _dse_failed "git $1 exited $2"
}

# _devdoc_sync_hold <top> — the locked part: the re-check, the HEAD read, the
# classification, the merge commit and the move. Reads DEVDOC_SYNC_BRANCH _DS_TIP
# _DS_NEW; sets _DS_KIND (new|same|ahead|behind|diverged) and _DS_S (the SHA to push).
# rc 1 after a refusal (_ds_set). A diverged merge goes through _devdoc_sync_entry
# (#1365): a conflicted one in push mode only, a clean one in both modes; a merge it
# changed carries a second message paragraph, "Merged by entry: <path>, <path>".
# A held index.lock is waited out (#1056) here and at the move, on ONE clock for the
# whole hold, silently (the sync prints one line at most; a bad knob value warns once).
# Whatever held it may have switched branch, committed or started a merge, so the state
# is re-read after each wait. A merge can still end after that read: git then refuses
# the move, and _devdoc_sync_move does not undo a move that git refused for it.
_devdoc_sync_hold() {
    local top="$1" b="$DEVDOC_SYNC_BRANCH" T="$_DS_TIP" H="" ilock="" rc=0 base="" M="" X="" erc=2 tree=""
    local -a msg=()
    _DS_KIND=""; _DS_S=""
    _devdoc_index_wait_start
    while :; do
        _devdoc_sync_state "$top" || return 1
        if [ "$_DS_BRANCH" != "$b" ]; then
            _ds_set refused head-moved "HEAD moved while the sync ran"
            return 1
        fi
        [ -n "$ilock" ] || ilock="$("$DEVAGENT_GIT" -C "$top" rev-parse --path-format=absolute --git-path index.lock 2>"$_DS_ERR")" || rc=$?
        if [ "$rc" -ne 0 ] || [ -z "$ilock" ]; then _ds_git_failed rev-parse "$rc" "$_DS_ERR"; return 1; fi
        [ -e "$ilock" ] || break
        if ! _devdoc_index_wait; then
            _ds_set refused index-lock "another git process holds $ilock"
            return 1
        fi
    done
    H="$("$DEVAGENT_GIT" -C "$top" rev-parse -q --verify 'HEAD^{commit}' 2>"$_DS_ERR")" || rc=$?
    if [ "$rc" -ne 0 ] || [ -z "$H" ]; then _ds_git_failed rev-parse "$rc" "$_DS_ERR"; return 1; fi
    if [ "$_DS_NEW" = 1 ]; then _DS_KIND=new; _DS_S="$H"; return 0; fi
    if [ "$H" = "$T" ]; then _DS_KIND=same; return 0; fi
    # One walk classifies: when one side contains the other, it is the merge base.
    rc=0; base="$("$DEVAGENT_GIT" -C "$top" merge-base "$H" "$T" 2>/dev/null)" || rc=$?
    case "$rc:$base" in
        0:"$T") _DS_KIND=ahead; _DS_S="$H"; return 0 ;;
        0:"$H") _DS_KIND=behind; X="$T" ;;
        0:?*) _DS_KIND=diverged ;;
        1:*) _ds_set refused unrelated "$b and origin/$b share no history" \
                 "Reconcile the two histories by hand; the next close retries."
             return 1 ;;
        *) _ds_git_failed merge-base "$rc"; return 1 ;;
    esac
    if [ "$_DS_KIND" = diverged ]; then
        rc=0; merge_forward_merge "$top" "$H" "$T" || rc=$?
        erc=2
        case "$rc" in
            0) # #1365: a WBS.md changed on both sides is merged by entry, in both modes;
               # git's clean tree stays when that would refuse or fails.
               erc=0; _devdoc_sync_entry "$top" "$H" "$T" clean || erc=$? ;;
            2) _ds_set refused git-failed "git merge-tree exited $MF_MERGE_RC"
               return 1 ;;
            *) if [ "$rc" -eq 1 ] && [ "$_DS_MODE" = push ]; then   # #1365: cleanup only
                   erc=0; _devdoc_sync_entry "$top" "$H" "$T" conflicted || erc=$?
               fi
               case "$erc" in
                   0) ;;
                   1) return 1 ;;
                   *) if [ "${#MF_CONFLICTED[@]}" -gt 0 ]; then _ds_paths "${MF_CONFLICTED[@]}"; else _DS_PATHS="(paths not named)"; fi
                      _ds_set refused conflict "merging origin/$b conflicts in $_DS_PATHS" \
                          "Merge origin/$b into $b by hand in $top; the next close pushes the result."
                      return 1 ;;
               esac ;;
        esac
        tree="$MF_MTREE"; msg=(-m "devdoc: merge origin/$b into $b ($_DS_SUBJ)")
        if [ "$erc" -eq 0 ]; then
            tree="$_DS_ETREE"; printf -v X '%s, ' "${_DS_EPATHS[@]}"
            msg+=(-m "Merged by entry: ${X%, }")
        fi
        rc=0
        M="$(GIT_AUTHOR_NAME=devagent GIT_AUTHOR_EMAIL=devagent@local \
            GIT_COMMITTER_NAME=devagent GIT_COMMITTER_EMAIL=devagent@local \
            "$DEVAGENT_GIT" -C "$top" commit-tree "$tree" -p "$H" -p "$T" \
            "${msg[@]}" 2>"$_DS_ERR")" || rc=$?
        if [ "$rc" -ne 0 ] || [ -z "$M" ]; then _ds_git_failed commit-tree "$rc" "$_DS_ERR"; return 1; fi
        X="$M"; _DS_S="$M"
    fi
    while ! _devdoc_sync_move "$top" "$H" "$X"; do
        # Only the index.lock refusal is retried, and only while HEAD, the branch and the
        # state are the ones read (a merge begun meanwhile leaves HEAD alone). The move
        # takes a new snapshot.
        [ "$DEVDOC_SYNC_REASON" = index-lock ] || return 1
        _devdoc_index_wait || return 1
        _devdoc_sync_state "$top" || return 1
        _devdoc_sync_at "$top" "$H" || return 1
        _ds_set off "" ""                    # a retry that succeeds leaves no refusal behind
    done
    return 0
}

# _devdoc_sync_at <top> <H> — rc 0 while HEAD is <H> on the sync's branch; else rc 1
# after the head-moved refusal (_ds_set).
_devdoc_sync_at() {
    local ref h
    ref="$("$DEVAGENT_GIT" -C "$1" symbolic-ref -q HEAD 2>/dev/null)" || ref=""
    h="$("$DEVAGENT_GIT" -C "$1" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" || h=""
    [ "$ref" != "refs/heads/$DEVDOC_SYNC_BRANCH" ] || [ "$h" != "$2" ] || return 0
    _ds_set refused head-moved "HEAD moved while the sync ran"
    return 1
}

# _devdoc_sync_move <top> <H> <X> — fast-forward the branch, index and tree from <H>
# to <X> under the lock: --ff-only (the branch moves only from the HEAD the sync
# read), --no-autostash and --no-overwrite-ignore (nothing local is lost, whatever
# the config), LC_ALL=C (the stderr parsed below is git's English). rc 1 after a
# refusal.
_devdoc_sync_move() {
    local top="$1" H="$2" X="$3" rc=0 p st line hdr="" ilock="" why=""
    local -a D=() gone=() left=()
    local -A xdel=() del=() existed=() w0=() nx=()
    _DS_EDITED=(); _DS_UNTRACKED=()
    # The paths the move would touch (xdel: the ones origin deletes).
    "$DEVAGENT_GIT" -C "$top" diff --no-renames --name-status -z "$H" "$X" >"$_DS_LIST" 2>"$_DS_ERR" || rc=$?
    if [ "$rc" -ne 0 ]; then _ds_git_failed diff "$rc" "$_DS_ERR"; return 1; fi
    while IFS= read -r -d '' st && IFS= read -r -d '' p; do
        D+=("$p"); [ "$st" != D ] || xdel[$p]=1
    done <"$_DS_LIST"
    # One scan gives both: every entry is W0 (tracked files that already differ from
    # the index), and the D entries are the deleted ones.
    devdoc_git_ro -C "$top" diff --no-renames --name-status -z >"$_DS_LIST" 2>"$_DS_ERR" || rc=$?
    if [ "$rc" -ne 0 ]; then _ds_git_failed diff "$rc" "$_DS_ERR"; return 1; fi
    while IFS= read -r -d '' st && IFS= read -r -d '' p; do
        w0[$p]=1; [ "$st" != D ] || del[$p]=1
    done <"$_DS_LIST"
    # Pre-move refusal (operator ruling): an unstaged deletion of a file origin
    # changed is a file in the way (git would re-create it); refuse, change nothing.
    # One origin deleted as well is not in the way: the move loses nothing there.
    for p in "${D[@]}"; do
        [ -z "${del[$p]+x}" ] || [ -n "${xdel[$p]+x}" ] || gone+=("$p")
    done
    if [ "${#gone[@]}" -gt 0 ]; then
        _DS_EDITED=("${gone[@]}")
        _ds_in_the_way
        return 1
    fi
    # The rest of the snapshot the rule-4 undo works from: which of the paths exist,
    # and which differ in the index from <X> (nx; the others are skip paths, whose
    # index already equals origin's, so git moves past them).
    for p in "${D[@]}"; do
        if [ -e "$top/$p" ] || [ -L "$top/$p" ]; then existed[$p]=1; fi
    done
    "$DEVAGENT_GIT" -C "$top" diff --cached --no-renames --name-only -z "$X" >"$_DS_LIST" 2>"$_DS_ERR" || rc=$?
    if [ "$rc" -ne 0 ]; then _ds_git_failed diff "$rc" "$_DS_ERR"; return 1; fi
    while IFS= read -r -d '' p; do nx[$p]=1; done <"$_DS_LIST"
    LC_ALL=C "$DEVAGENT_GIT" -C "$top" merge --ff-only --no-autostash --no-overwrite-ignore "$X" \
        </dev/null >/dev/null 2>"$_DS_ERR" || rc=$?
    if [ "$rc" -eq 0 ]; then
        # The move finished, but a file origin deleted could not be deleted here
        # (git exits 0 then, U9): the outcome stands and the warning names it.
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            if [[ "$line" =~ unable\ to\ unlink\ \'([^\']+)\'\:\ (.+)$ ]]; then
                left+=("${BASH_REMATCH[1]}"); [ -n "$why" ] || why="${BASH_REMATCH[2]}"
            fi
        done <"$_DS_ERR"
        if [ "${#left[@]}" -gt 0 ]; then
            _ds_paths "${left[@]}"
            _DS_LEFT_WHY="the move could not delete $_DS_PATHS, which origin deleted ($why); it is now an untracked copy of the version in ${H:0:7}"
            _DS_LEFT_NEXT="Once access is fixed, delete it (its content is in ${H:0:7}, so nothing is lost); a later commit could otherwise add it back."
        fi
        return 0
    fi
    # A failed move, classified in this order. 1: HEAD or the branch changed (decided
    # by state, never by git's wording).
    _devdoc_sync_at "$top" "$H" || return 1
    # 2: git's pre-check named files in the way; 3: another git process holds the
    # index lock. stderr is git's English (LC_ALL=C), read line by line.
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        case "$line" in
            *"would be overwritten by merge:"|*"would be removed by merge:"|*"would lose untracked files in them:")
                case "$line" in *"Your local changes"*) hdr=edited ;; *) hdr=untracked ;; esac ;;
            $'\t'?*)
                case "$hdr" in
                    edited) _DS_EDITED+=("${line#$'\t'}") ;;
                    untracked) _DS_UNTRACKED+=("${line#$'\t'}") ;;
                esac ;;
            *) hdr=""
               if [[ "$line" =~ $_DEVDOC_INDEX_LOCK_RE ]]; then ilock="${BASH_REMATCH[1]}"; fi ;;
        esac
    done <"$_DS_ERR"
    if [ "${#_DS_EDITED[@]}" -gt 0 ] || [ "${#_DS_UNTRACKED[@]}" -gt 0 ]; then
        _ds_in_the_way
        return 1
    fi
    if [ -n "$ilock" ]; then
        _ds_set refused index-lock "another git process holds $ilock"
        return 1
    fi
    # 4: another process's merge or cherry-pick in progress, or unmerged entries (a
    # conflicted `git stash pop` leaves no marker). git refuses a merge over these before
    # it writes, so there is nothing to undo, and the undo's reset would wipe that
    # conflict from the index (#1056). git does not refuse over a clean revert or `git
    # am`: such a move may have written, so it is undone.
    devdoc_mid_operation "$top" || true
    case "$DEVDOC_MID_OP:$(devdoc_git_ro -C "$top" ls-files -u 2>/dev/null)" in
        merge:*|cherry-pick:*|*:?*)
            _devdoc_sync_state "$top" || return 1
            _ds_git_failed merge "$rc" "$_DS_ERR"
            return 1 ;;
    esac
    # 5: anything else with HEAD unmoved: undo whatever the move wrote (rule 4).
    _devdoc_sync_undo "$top" "$H" "$rc"
    return 1
}

# _devdoc_sync_undo <top> <H> <merge rc> — rule 4: a move that failed with HEAD
# unmoved has written origin's version of some paths, deleted some and created some.
# Two shapes: it stopped part-way in the tree (on Windows, a file another program
# holds open), with the index unmoved; or it failed at its last step, the ref update
# (another process holds refs/heads/<b>.lock), with the index and tree already moved.
# So the index entries of every non-skip path go back to <H> first (a no-op in the
# first shape: before the move they equalled <H>, or git would have refused), then
# the tree is put back from the index. Called by _devdoc_sync_move, whose D, existed,
# w0 and nx it reads (bash's dynamic scope). Never keyed on one phrase. Paths git
# named are named in the warning but NOT exempt: git may have unlinked one before it
# failed to create its replacement, and a held file it never touched does not differ
# from the index, so it is not restored. Skip paths (rule 3 keeps a further edit) are
# left alone. Lossless: after the pre-move refusal W0 ∩ D holds only skip paths and
# paths both sides deleted, so every restored path matched the index before the move.
_devdoc_sync_undo() {
    local top="$1" H="$2" mrc="$3" p line r=0 detail=""
    local -a named=() back=() restore=() removed=() bad=() pairs=()
    local -A why=() w1=() w2=()
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        if [[ "$line" =~ unable\ to\ unlink\ (old\ )?\'([^\']+)\'\:\ (.+)$ ]]; then
            p="${BASH_REMATCH[2]}"; line="${BASH_REMATCH[3]}"
        elif [[ "$line" =~ unable\ to\ create\ file\ ([^:]+)\:\ (.+)$ ]]; then
            p="${BASH_REMATCH[1]}"; line="${BASH_REMATCH[2]}"
        else
            continue
        fi
        [ -n "${why[$p]+x}" ] || { why[$p]="$line"; named+=("$p"); }
    done <"$_DS_ERR"
    _ds_git_failed merge "$mrc" "$_DS_ERR"; detail="$_DS_WHY"     # kept for the no-change case
    for p in "${D[@]}"; do [ -z "${nx[$p]+x}" ] || back+=("$p"); done
    if [ "${#back[@]}" -gt 0 ]; then
        printf '%s\0' "${back[@]}" >"$_DS_LIST"
        GIT_LITERAL_PATHSPECS=1 "$DEVAGENT_GIT" -C "$top" reset -q "$H" --pathspec-from-file=- --pathspec-file-nul \
            <"$_DS_LIST" >/dev/null 2>&1 || r=$?
    fi
    if [ "$r" -eq 0 ]; then
        devdoc_git_ro -C "$top" diff --no-renames --name-only -z >"$_DS_LIST" 2>/dev/null || r=$?
        while IFS= read -r -d '' p; do w1[$p]=1; done <"$_DS_LIST"
    fi
    for p in "${D[@]}"; do
        [ -n "${nx[$p]+x}" ] || continue                             # skip: index = target before the move
        if [ "$r" -ne 0 ]; then bad+=("$p"); continue; fi            # cannot tell what changed
        if [ -n "${w1[$p]+x}" ] && [ -z "${w0[$p]+x}" ]; then restore+=("$p"); fi
        if [ -z "${existed[$p]+x}" ] && { [ -e "$top/$p" ] || [ -L "$top/$p" ]; }; then
            rm -f -- "$top/$p" 2>/dev/null || true
            removed+=("$p")
        fi
    done
    if [ "${#restore[@]}" -gt 0 ]; then
        printf '%s\0' "${restore[@]}" >"$_DS_LIST"
        GIT_LITERAL_PATHSPECS=1 "$DEVAGENT_GIT" -C "$top" checkout --pathspec-from-file=- --pathspec-file-nul \
            <"$_DS_LIST" >/dev/null 2>&1 || true
        r=0; devdoc_git_ro -C "$top" diff --no-renames --name-only -z >"$_DS_LIST" 2>/dev/null || r=$?
        while IFS= read -r -d '' p; do w2[$p]=1; done <"$_DS_LIST"
        for p in "${restore[@]}"; do
            if [ "$r" -ne 0 ] || [ -n "${w2[$p]+x}" ]; then bad+=("$p"); fi
        done
    fi
    for p in "${removed[@]}"; do
        if [ -e "$top/$p" ] || [ -L "$top/$p" ]; then bad+=("$p"); fi
    done
    if [ "${#named[@]}" -eq 0 ] && [ "${#restore[@]}" -eq 0 ] && [ "${#removed[@]}" -eq 0 ] && [ "${#bad[@]}" -eq 0 ]; then
        return 0                                                     # nothing changed: git-failed stands
    fi
    if [ "${#named[@]}" -gt 0 ]; then
        for p in "${named[@]}"; do pairs+=("$p: ${why[$p]}"); done
        _ds_paths "${pairs[@]}"
        line="the move stopped part-way at $_DS_PATHS; "
    else
        line="the move stopped part-way (${detail}); "
    fi
    if [ "${#bad[@]}" -eq 0 ]; then
        line="${line}the move was undone"
    else
        _ds_paths "${bad[@]}"
        line="${line}$_DS_PATHS could not be restored and hold origin's content, not a local edit"
    fi
    if [ "${#named[@]}" -gt 0 ]; then
        _ds_paths "${named[@]}"
        _ds_set refused part-way "$line" \
            "Free or fix access to $_DS_PATHS (on Windows another program may hold it open); the next close retries."
    else
        _ds_set refused part-way "$line"
    fi
}

# _ds_in_the_way — the in-the-way refusal from _DS_EDITED (edited or deleted tracked
# files) and _DS_UNTRACKED (untracked or ignored files). The remedy never says
# discard and never implies add -f (operator rulings).
_ds_in_the_way() {
    local next="" reason
    _ds_paths "${_DS_EDITED[@]}" "${_DS_UNTRACKED[@]}"
    reason="uncommitted files are in the way of origin's changes: $_DS_PATHS"
    if [ "${#_DS_EDITED[@]}" -gt 0 ]; then
        _ds_paths "${_DS_EDITED[@]}"
        next="Commit the edits to $_DS_PATHS, or let the session that owns them close."
    fi
    if [ "${#_DS_UNTRACKED[@]}" -gt 0 ]; then
        _ds_paths "${_DS_UNTRACKED[@]}"
        next="${next:+$next }Move $_DS_PATHS aside (origin now tracks them), or let the session that owns them close."
    fi
    _ds_set refused in-the-way "$reason" "$next The next close retries."
}

# _ds_paths <path>… — _DS_PATHS lists at most 5 of them, then (+N more).
_ds_paths() {
    local n="$#" s
    printf -v s '%s, ' "${@:1:5}"; s="${s%, }"
    [ "$n" -le 5 ] || s="$s (+$((n - 5)) more)"
    _ds_cap "$s"; _DS_PATHS="$_DS_CAPPED"
}

# devdoc_sync <devdoc_dir> <issue|-> <budget_secs> [<mode>] — sync the repository
# holding <devdoc_dir> with origin's branch of the local branch's name. rc 0: nothing
# to warn about; rc 1: DEVDOC_SYNC_LINE is the one line to print. Never anything else.
#   <mode>  absent or empty = push (cleanup, step 24). no-push (#1149, step 21's wbs
#           update): the same fetch and locked move, one attempt at the lock
#           (DEVAGENT_DEVDOC_LOCK_TIMEOUT=0 for that acquire only), and no push. Any
#           other value refuses (bad-mode) before every check and every git call.
#   DEVDOC_SYNC_OUTCOME  off | same | pushed | fast-forwarded | merged | refused | skipped
#                        no-push adds ahead (nothing to bring in); there fast-forwarded
#                        and merged are local only, and pushed is never set
#   DEVDOC_SYNC_REASON   the warning's token (conflict, in-the-way, budget, …), or empty.
#                        entry-merge (#1365): a clean merge's entry merge failed; git's
#                        tree was kept, the line names the file and the exit code, and
#                        the outcome stays merged (rc 1 all the same)
#   DEVDOC_SYNC_REPO     the repository's toplevel; DEVDOC_SYNC_BRANCH its branch
#   DEVDOC_SYNC_LINE     devDoc sync <refused|skipped|finished> for <repo> (<branch>): <reason>. <count>. <next>
#                        no-push: no count, and the step-21 tail (see _devdoc_sync_line)
# <budget_secs> bounds the sum of the network calls; the lock wait spends none of it.
# A diverged merge's WBS.md, WBS-ownership.jsonl and pothole registers are merged by
# entry (#1365, _devdoc_sync_entry): a conflicted merge in push mode only, a clean
# merge's both-changed WBS.md in both modes; a refusal names the file, entry and key.
# A trust check on the devDoc's origin (#958) belongs here, inside devdoc_sync, so
# that it covers both callers.
# shellcheck disable=SC2034  # the DEVDOC_SYNC_* globals are the return channel — read by cleanup.sh
devdoc_sync() {
    DEVDOC_SYNC_OUTCOME=off; DEVDOC_SYNC_REASON=""; DEVDOC_SYNC_REPO=""; DEVDOC_SYNC_BRANCH=""; DEVDOC_SYNC_LINE=""
    _DS_WHY=""; _DS_NEXT=""; _DS_ALSO=""; _DS_EWARN=""; _DS_TMPD=""; _DS_ERR=/dev/null; _DS_LIST=/dev/null; _DS_DETACHED=0; _DS_BRANCH=""
    _DS_ISSUE="$2"; _DS_BUDGET="$3"; _DS_MODE="${4:-push}"; _DS_SUBJ="$_DS_ISSUE cleanup"
    _DS_LEFT_WHY=""; _DS_LEFT_NEXT=""; _DS_KIND=""; _DS_LOCK_WAIT="${DEVAGENT_DEVDOC_LOCK_TIMEOUT:-}"
    case "$_DS_MODE" in
        push) ;;
        no-push)
            _DS_LOCK_WAIT=0
            case "$_DS_ISSUE" in ""|-) _DS_SUBJ="wbs update" ;; *) _DS_SUBJ="$_DS_ISSUE wbs update" ;; esac ;;
        *) _ds_set skipped bad-mode "unknown sync mode '$_DS_MODE'"; _DS_MODE=push ;;
    esac
    [ -n "$DEVDOC_SYNC_REASON" ] || _devdoc_sync_body "$1" || true
    if [ -n "$_DS_LEFT_WHY" ]; then                                  # a held deleted file (Task 5)
        if [ -z "$DEVDOC_SYNC_REASON" ]; then
            DEVDOC_SYNC_REASON=leftover; _DS_WHY="$_DS_LEFT_WHY"; _DS_NEXT="$_DS_LEFT_NEXT"
        else
            _DS_ALSO="$_DS_LEFT_WHY. $_DS_LEFT_NEXT"
        fi
    fi
    if [ -n "$_DS_EWARN" ]; then                                     # a failed clean entry merge (#1365)
        if [ -z "$DEVDOC_SYNC_REASON" ]; then
            DEVDOC_SYNC_REASON="entry-merge"; _DS_WHY="$_DS_EWARN"
            _DS_NEXT="The sync went on with git's merge; the next merge tries by entry again."
        else
            _DS_ALSO="${_DS_ALSO:+$_DS_ALSO }$_DS_EWARN."
        fi
    fi
    [ -z "$_DS_TMPD" ] || rm -rf "$_DS_TMPD" 2>/dev/null || true
    [ -n "$DEVDOC_SYNC_REASON" ] || return 0
    _devdoc_sync_line
    return 1
}

# _devdoc_sync_body <devdoc_dir> — devdoc_sync's steps; the issue and the budget are
# _DS_ISSUE and _DS_BUDGET.
_devdoc_sync_body() {
    local devdoc_dir="$1" top b dl t0 rc=0 lrc=0 hrc=0 prc=0 frc=0 pre="" cur=""
    devdoc_sync_repo "$devdoc_dir" || return 0
    top="$DEVDOC_SYNC_TOP"; DEVDOC_SYNC_REPO="$top"
    rc=0; _devdoc_sync_state "$top" || rc=$?
    b="$_DS_BRANCH"; DEVDOC_SYNC_BRANCH="$b"
    [ "$rc" -eq 0 ] || return 0
    if ! command -v timeout >/dev/null 2>&1; then
        _ds_set skipped no-timeout "timeout(1) is not on PATH, so the network calls cannot be bounded" \
            "Put coreutils' timeout on PATH; the next close retries."
        return 0
    fi
    # 1. The ask and the fetch, unlocked.
    pre="$("$DEVAGENT_GIT" -C "$top" rev-parse -q --verify "refs/remotes/origin/$b" 2>/dev/null)" || pre=""
    bounded_now_us; dl=$((BOUNDED_NOW_US + _DS_BUDGET * 1000000))
    upstream_branch_tip "$top" "$b" "$_DS_BUDGET" "$dl" || true
    _DS_TMPD="$(mktemp -d 2>/dev/null)" || _DS_TMPD=""
    if [ -z "$_DS_TMPD" ] || [ ! -d "$_DS_TMPD" ]; then
        _DS_TMPD=""
        _ds_set skipped no-tmp "a temporary directory could not be created" "Skipped for this close; the next close retries."
        return 0
    fi
    _DS_ERR="$_DS_TMPD/err"; _DS_LIST="$_DS_TMPD/list"
    _DS_TIP=""; _DS_NEW=0
    case "$UPSTREAM_TIP" in
        "(unreachable)")
            case "$UPSTREAM_ASK_RC" in
                124|137) _ds_budget ;;
                *) _ds_set refused fetch-failed "the fetch failed ($UPSTREAM_TIP_WHY)" ;;
            esac
            return 0 ;;
        "(unpushed)") _DS_NEW=1 ;;
        *)
            _DS_TIP="$UPSTREAM_TIP"
            case "$UPSTREAM_FETCH_RC" in
                ""|0) ;;
                budget|124|137) _ds_budget; return 0 ;;
                *)  # Another session's fetch may have moved origin/<b> at the same moment
                    # ("cannot lock ref"): done when the ref moved and the tip is here;
                    # otherwise one retry, within the budget.
                    cur="$("$DEVAGENT_GIT" -C "$top" rev-parse -q --verify "refs/remotes/origin/$b" 2>/dev/null)" || cur=""
                    if [ "$cur" = "$pre" ] || ! "$DEVAGENT_GIT" -C "$top" cat-file -e "$_DS_TIP^{commit}" 2>/dev/null; then
                        if ! bounded_secs_left "$dl" "$_DS_BUDGET"; then _ds_budget; return 0; fi
                        _upstream_fetch_branch "$top" "$BOUNDED_SECS" "$b" 2>/dev/null || frc=$?
                        case "$frc" in
                            0) ;;
                            124|137) _ds_budget; return 0 ;;
                            *) _ds_set refused fetch-failed "the fetch failed (git fetch exited $frc)"
                               return 0 ;;
                        esac
                    fi ;;
            esac
            if ! "$DEVAGENT_GIT" -C "$top" cat-file -e "$_DS_TIP^{commit}" 2>/dev/null; then
                _ds_set refused fetch-failed "the fetch failed (origin's $b tip $_DS_TIP is not here after it)"
                return 0
            fi
            [ -n "$UPSTREAM_FETCH_RC" ] || _devdoc_sync_track "$top" "$b" "$_DS_TIP" ;;
    esac
    # 2. One short hold: no network call under the lock; the wait spends no budget.
    bounded_now_us; t0="$BOUNDED_NOW_US"
    DEVAGENT_DEVDOC_LOCK_TIMEOUT="$_DS_LOCK_WAIT" \
        devdoc_lock_acquire "$devdoc_dir" "$_DS_ISSUE" "the next close" 2>/dev/null || lrc=$?   # no-push: one attempt (#1149)
    case "$lrc" in
        0) ;;
        1) _ds_set skipped lock-busy "the devDoc lock is busy" "Skipped for this close; the next close retries."; return 0 ;;
        *) _ds_set skipped lock-location "the devDoc lock location cannot be determined" "Skipped for this close; the next close retries."; return 0 ;;
    esac
    _devdoc_sync_hold "$top" || hrc=$?
    devdoc_lock_release
    bounded_now_us; dl=$((dl + BOUNDED_NOW_US - t0))
    [ "$hrc" -eq 0 ] || return 0
    case "$_DS_KIND" in
        same) DEVDOC_SYNC_OUTCOME=same; return 0 ;;
        behind) DEVDOC_SYNC_OUTCOME=fast-forwarded; return 0 ;;
    esac
    if [ "$_DS_MODE" = no-push ]; then                               # step 21 never pushes (#1149)
        case "$_DS_KIND" in
            diverged) DEVDOC_SYNC_OUTCOME=merged ;;
            *) DEVDOC_SYNC_OUTCOME=ahead ;;
        esac
        return 0
    fi
    # 3. The push, unlocked, bounded by what is left of the budget.
    if ! bounded_secs_left "$dl" "$_DS_BUDGET"; then _ds_budget; return 0; fi
    LC_ALL=C GIT_TERMINAL_PROMPT=0 bounded_call "$BOUNDED_SECS" "$DEVAGENT_GIT" -C "$top" \
        push origin "$_DS_S:refs/heads/$b" </dev/null >/dev/null 2>"$_DS_ERR" || prc=$?
    if [ "$prc" -ne 0 ]; then
        _ds_push_failed "$prc"                                       # never retried within one close
        return 0
    fi
    _devdoc_sync_track "$top" "$b" "$_DS_S"
    case "$_DS_KIND" in
        diverged) DEVDOC_SYNC_OUTCOME=merged ;;
        *) DEVDOC_SYNC_OUTCOME=pushed ;;
    esac
    return 0
}

# _ds_push_failed <rc> — classify a failed push from git's stderr (LC_ALL=C), in
# order: the bound expired; origin moved (` ! [rejected] … (fetch first|non-fast-forward)`);
# origin moved DURING the push (another push won receive-pack's ref lock: `cannot lock
# ref … but expected …` in the reject reason or a `remote:` line); the remote refused
# it (` ! [remote rejected] `, quoting up to 3 `remote:` lines with their padding
# stripped); anything else is git-failed.
_ds_push_failed() {
    local line t rej="" rrej="" kind="" rl="" race=""
    local -a remote=()
    case "$1" in 124|137) _ds_budget; return 0 ;; esac
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        case "$line" in *"cannot lock ref"*"but expected"*) race=1 ;; esac
        if [ -z "$rej" ] && [[ "$line" =~ ^\ !\ \[rejected\]\ .*\((fetch\ first|non-fast-forward)\)$ ]]; then
            rej="${line# }"; kind="${BASH_REMATCH[1]}"
        elif [ -z "$rrej" ] && [[ "$line" =~ ^\ !\ \[remote\ rejected\]\  ]]; then
            rrej="${line# }"
        elif [[ "$line" =~ ^remote:\ ?(.*)$ ]]; then
            t="${BASH_REMATCH[1]}"; t="${t%"${t##*[![:space:]]}"}"
            [ -z "$t" ] || [ "${#remote[@]}" -ge 3 ] || remote+=("remote: $t")
        fi
    done <"$_DS_ERR"
    if [ -n "$rej" ]; then
        _ds_cap "$rej"
        _ds_set refused origin-moved "origin/$DEVDOC_SYNC_BRANCH moved before the push ($kind): $_DS_CAPPED"
    elif [ -n "$rrej" ] && [ -n "$race" ]; then
        _ds_cap "$rrej"
        _ds_set refused origin-moved "origin/$DEVDOC_SYNC_BRANCH moved during the push (another push updated it first): $_DS_CAPPED"
    elif [ -n "$rrej" ]; then
        if [ "${#remote[@]}" -gt 0 ]; then
            printf -v rl '%s; ' "${remote[@]}"
        fi
        _ds_cap "$rl$rrej"
        _ds_set refused remote-refused "origin refused the push: $_DS_CAPPED" "Fix what the remote names; the next close retries."
    else
        _ds_git_failed push "$1" "$_DS_ERR"
    fi
}

# _ds_budget — the time budget ran out, during a call or before the next could start.
# After a diverged merge (the push is the only call left) the line says the merge
# commit is here, unpushed.
_ds_budget() {
    local reason="the time budget ran out (DEVAGENT_DEVDOC_SYNC_SECS=$_DS_BUDGET)"
    [ "$_DS_KIND" != diverged ] \
        || reason="$reason before the push; origin/$DEVDOC_SYNC_BRANCH is merged into $DEVDOC_SYNC_BRANCH here, not yet pushed"
    _ds_set skipped budget "$reason" "Skipped for this close; the next close retries."
}

# _devdoc_sync_line — DEVDOC_SYNC_LINE from the recorded reason. The count is read
# after any move; a HEAD with no branch shows as (detached HEAD), with no count.
# no-push (#1149) drops the count (cleanup reports it). A refusal or skip there keeps
# the core's remedy without its "the next close retries" clause, drops a remedy that
# only says when the close retries (and conflict's hand merge, which cleanup's warning
# gives), and ends "This step uses this machine's copy; the next cleanup syncs again."
# shellcheck disable=SC2034  # DEVDOC_SYNC_LINE is the return channel — read by cleanup.sh
_devdoc_sync_line() {
    local verb br count="" next="$_DS_NEXT"
    case "$DEVDOC_SYNC_OUTCOME" in
        skipped) verb=skipped ;;
        refused) verb=refused ;;
        *) verb=finished ;;
    esac
    if [ -n "$DEVDOC_SYNC_BRANCH" ]; then
        br="($DEVDOC_SYNC_BRANCH)"
        if [ "$_DS_MODE" != no-push ]; then
            devdoc_unpushed_text "$DEVDOC_SYNC_REPO" "$DEVDOC_SYNC_BRANCH" || true
            count=" $DEVDOC_UNPUSHED_TEXT."
        fi
    elif [ "$_DS_DETACHED" = 1 ]; then
        br="(detached HEAD)"
    else
        br="(branch unknown)"
    fi
    if [ "$_DS_MODE" = no-push ] && [ "$verb" != finished ]; then
        case "$DEVDOC_SYNC_REASON:$next" in
            conflict:*|*:"The next close retries."|*:"Skipped for this close; the next close retries.") next="" ;;
            *:*"; the next close retries.") next="${next%; the next close retries.}." ;;
            *:*" The next close retries.") next="${next% The next close retries.}" ;;
        esac
        next="${next:+$next }This step uses this machine's copy; the next cleanup syncs again."
    fi
    DEVDOC_SYNC_LINE="devDoc sync $verb for $DEVDOC_SYNC_REPO $br: ${_DS_WHY%.}.$count $next${_DS_ALSO:+ Also: $_DS_ALSO}"
    # git's and the remote's text is quoted in it: no control character survives
    # (an escape sequence or a carriage return could repaint the terminal line).
    DEVDOC_SYNC_LINE="${DEVDOC_SYNC_LINE//[[:cntrl:]]/?}"
}
