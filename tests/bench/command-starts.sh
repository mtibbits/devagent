#!/usr/bin/env bash
# tests/bench/command-starts.sh — #1199: count what devagent's most-run commands
# start (python3, forks, programs) and time them, in one fixed fixture, so a base
# commit and a change can be compared like for like.
#
# usage: command-starts.sh [--command NAME|all] [--projects N] [--tree DIR]
#        [--label TEXT] [--reps R] [--count-only] [--rank]
#        [--lines N [--tail-revision]]
#
# Commands (each run from p1's main checkout, against DIR's scripts):
#   next               bash DIR/scripts/next.sh p1              prints `→ Run /devagent:quality p1`,
#                                                           then ` Issue-1` since #884
#   next-issue         bash DIR/scripts/next.sh p1 Issue-1      the same, in the form #884 prints
#   checklist-advance  checklist-advance.sh <issue-dir>         prints `now at step 11`
#   checklist-log      checklist-log.sh <issue-dir> quality …   rc 0, the line is under `## Log`
#   checklist-mark     checklist-mark.sh <issue-dir> 10 '~'    prints `step 10 → [~]`
#   checklist-stuck    checklist-stuck.sh <issue-dir> …         prints `marked step 10 (quality) [!]`
#   where              bash DIR/scripts/where.sh p1             prints `Current step: 10 (quality) [ ]`
#   status             bash DIR/scripts/status.sh               prints `── p1 ──`
# Controls, which #1199 does not set out to change (CLAUDE_PLUGIN_ROOT = DIR):
#   hook-sessionstart          hooks/session-rehydrate.sh (it runs where.sh, so
#                              it may move with where.sh)          rc 0
#   hook-git-guard, hook-active-pointer-guard, hook-commit-guard
#                              the three PreToolUse:Bash hooks, stdin = one
#                              `ls -la` Bash call                  rc 0
# A run whose verdict is wrong is not a count: the bench says why and exits 1.
#
# Fixture (a temporary root, removed on exit; the operator's config is never
# read): DA_HOME=<root>/da and HOME=<root>/home are siblings. N projects p1…pN,
# each with devdoc_dir and source_dir; p1's source_dir is a `git init` checkout
# and the cwd of every run; p1 sets session_rehydrate = true, and
# state/_active.toml points at p1, so the SessionStart control reaches where.sh.
# state/p1.toml holds active_issue = "Issue-1" and its issue_dir;
# Issue-1/checklist.md is templates/checklist-standard.md with rows 0-9 done, so
# step 10 (quality, skill-backed) is next and next.sh only prints its hand-off.
# The issue folder is restored from a pristine copy before every run. No trust
# policy exists: sourcing tests/lib/bats-helpers.bash (the hermetic env) refuses
# a host carrying one, and pins TZ=UTC, LC_ALL=C.UTF-8 and
# GIT_CONFIG_GLOBAL=GIT_CONFIG_SYSTEM=/dev/null, which the header records.
# Every run starts from `env` with bench_unset_args (tests/lib/bench-common.bash)
# plus -u PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT -u DEVAGENT_UNATTENDED (bats-helpers
# exports PLUGIN_ROOT; #699), then sets only its own.
#
# --lines N pads that checklist to N lines with log lines after its `## Log` heading
# (#1290: the long-file case). --tail-revision then appends a `## Revision 2` block in
# the same state after them, as revise.sh appends one, so the step rows that matter are
# the last lines of the file and it is longer than N by the block. Both are named in
# the header line.
#
# Counting:
#   py, verbs  a run with the python3 spawn log (tests/lib/python3-spawn-log.bash)
#              first on PATH: its starts, and <script>:<verb>:<count> in
#              first-seen order (as tests/bench/config-reads.sh prints them)
#   awk        the `awk` starts of the same run, by a logger beside the python3 one, so
#              they are counted on Git Bash too (#1290)
#   forks, programs, top
#              a SEPARATE run with no shim, under
#              `strace -ff -qq -e trace=execve,clone,clone3,fork,vfork -o <prefix>`
#              (one file per process): forks = files - 1; programs = execve
#              lines returning 0, by basename; top = the 5 most-run programs.
#              strace is usable only when that command, run on `true`, exits 0
#              and writes an `execve(` line (Git Bash's Cygwin strace does not).
#              Without it the header says strace=unavailable:<reason> and every
#              fork field is `-`, never 0.
#   --rank     one more run under xtrace (SHELLOPTS=…:xtrace, trace on its own
#              fd, PS4 = '+$BASHPID<TAB>${BASH_SOURCE[0]##*/}:${FUNCNAME[0]:-main}<TAB>'):
#              each subshell or child bash (a new $BASHPID) is charged to the
#              file:function of its first traced line; prints the top 8 as
#              `rank cmd=<name> <file>:<function>=<n>[,…]`.
#   ms_*       R timed runs with no shim and no strace: median, (max - min) / 2,
#              min, max, in ms; `-` under --count-only.
#
# Output:
#   # command-starts label=<sha|unversioned> tree=<dir> host=<uname -sr> bash=<ver> python3=<ver> strace=<linux|unavailable:<reason>> reps=<R> date=<UTC> pins=<TZ,LC_ALL,GIT_CONFIG_*>[ lines=<N>[ tail-revision=1]]
#   cmd=<name> projects=<N> py=<n> verbs=<list>|- forks=<n|-> programs=<n|-> top=<prog>:<n>[,…]|- awk=<n> ms_median=<m|-> ms_spread=<s|-> ms_min=<a|-> ms_max=<b|->
#   rank cmd=<name> <file>:<function>=<n>[,…]          (--rank only)
#
# Defaults: --command all, --projects 2, DIR = the repo holding this bench,
# label = `git -C DIR rev-parse HEAD` when DIR is a git top level with a clean
# status, else `unversioned` (never evidence: name the commit); 5 reps. Needs
# bash >= 5 (EPOCHREALTIME). CI never runs this script; time it on a quiet host.
# rc 0 ok; rc 1 a run's verdict was wrong; rc 2 usage or environment.

set -uo pipefail

_usage() {
  echo "usage: command-starts.sh [--command NAME|all] [--projects N] [--tree DIR] [--label TEXT] [--reps R] [--count-only] [--rank] [--lines N [--tail-revision]]" >&2
  exit 2
}
_env_die() { echo "command-starts: $*" >&2; exit 2; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(cd "$HERE/../.." && pwd)"
LABEL="" REPS=5 COUNT_ONLY=0 WHICH=all NPROJ=2 RANK=0 LINES_N="" TAIL_REV=0
while [ $# -gt 0 ]; do
  case "$1" in
    --command)    [ $# -ge 2 ] || _usage; WHICH="$2"; shift 2 ;;
    --projects)   [ $# -ge 2 ] || _usage; NPROJ="$2"; shift 2 ;;
    --tree)       [ $# -ge 2 ] || _usage; TREE="$2"; shift 2 ;;
    --label)      [ $# -ge 2 ] || _usage; LABEL="$2"; shift 2 ;;
    --reps)       [ $# -ge 2 ] || _usage; REPS="$2"; shift 2 ;;
    --count-only) COUNT_ONLY=1; shift ;;
    --rank)       RANK=1; shift ;;
    --lines)      [ $# -ge 2 ] || _usage; LINES_N="$2"; shift 2 ;;
    --tail-revision) TAIL_REV=1; shift ;;
    -h|--help)    _usage ;;
    *)            echo "command-starts: unknown argument '$1'" >&2; _usage ;;
  esac
done

ALL_CMDS=(next next-issue checklist-advance checklist-log checklist-mark checklist-stuck where status
          hook-sessionstart hook-git-guard hook-active-pointer-guard hook-commit-guard)
if [ "$WHICH" = all ]; then
  CMDS=("${ALL_CMDS[@]}")
else
  CMDS=()
  for _c in "${ALL_CMDS[@]}"; do [ "$_c" = "$WHICH" ] && CMDS=("$_c"); done
  [ "${#CMDS[@]}" -eq 1 ] || { echo "command-starts: unknown --command '$WHICH'" >&2; _usage; }
fi
[[ "$NPROJ" =~ ^[0-9]+$ ]] || _env_die "--projects must be a whole number (got '$NPROJ')"
NPROJ=$((10#$NPROJ))
[ "$NPROJ" -ge 1 ] || _env_die "--projects must be at least 1"
[[ "$REPS" =~ ^[0-9]+$ ]] || _env_die "--reps must be a whole number (got '$REPS')"
REPS=$((10#$REPS))   # "08" is eight, not an octal error
if [ "$COUNT_ONLY" -eq 0 ] && [ "$REPS" -lt 5 ]; then
  _env_die "--reps must be at least 5 for timed runs (got $REPS); use --count-only for the counts alone"
fi
if [ -n "$LINES_N" ]; then
  [[ "$LINES_N" =~ ^[0-9]{1,7}$ ]] || _env_die "--lines must be a whole number of at most 7 digits (got '$LINES_N')"
  LINES_N=$((10#$LINES_N))
elif [ "$TAIL_REV" -eq 1 ]; then
  _env_die "--tail-revision needs --lines"
fi
[ -n "${EPOCHREALTIME:-}" ] || _env_die "needs bash >= 5 for EPOCHREALTIME (this is bash ${BASH_VERSION})"
[ -d "$TREE" ] || _env_die "--tree '$TREE' is not a directory"
TREE="$(cd "$TREE" && pwd)"
for _f in scripts/next.sh scripts/where.sh scripts/status.sh scripts/checklist-advance.sh \
          scripts/checklist-log.sh scripts/checklist-mark.sh scripts/checklist-stuck.sh \
          hooks/session-rehydrate.sh hooks/git-guard.sh hooks/active-pointer-guard.sh \
          hooks/commit-guard.sh templates/checklist-standard.md; do
  [ -f "$TREE/$_f" ] || _env_die "--tree '$TREE' has no $_f"
done

# the hermetic env: pins TZ/locale/git config and refuses a host trust policy
# shellcheck source=../lib/bats-helpers.bash
. "$HERE/../lib/bats-helpers.bash" || _env_die "refused by the hermetic env (tests/lib/hermetic-env.bash)"
# shellcheck source=../lib/python3-spawn-log.bash
. "$HERE/../lib/python3-spawn-log.bash"
# shellcheck source=../lib/bench-common.bash
. "$HERE/../lib/bench-common.bash"
REAL_PY="$(command -v python3 2>/dev/null)" || REAL_PY=""
case "$REAL_PY" in /*) : ;; *) _env_die "python3 resolves to '$REAL_PY', not an absolute path" ;; esac
PY_VER="$("$REAL_PY" -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])')" \
  || _env_die "cannot run $REAL_PY"
command -v git >/dev/null 2>&1 || _env_die "git is not on PATH"

if [ -z "$LABEL" ]; then
  LABEL="unversioned"
  _top="$(git -C "$TREE" rev-parse --show-toplevel 2>/dev/null)" || _top=""
  if [ -n "$_top" ] && [ "$_top" -ef "$TREE" ] \
     && [ -z "$(git -C "$TREE" status --porcelain 2>/dev/null)" ]; then
    LABEL="$(git -C "$TREE" rev-parse HEAD)"
  fi
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/command-starts.XXXXXX")" || _env_die "mktemp failed"
trap 'rm -rf "$WORK"' EXIT
WORK="$(cd "$WORK" && pwd)"

# ---- strace ------------------------------------------------------------------
# shellcheck disable=SC2054  # the commas are strace's syscall list, one argument
STRACE_ARGS=(-ff -qq -e trace=execve,clone,clone3,fork,vfork)
STRACE_STATE="linux"
if ! command -v strace >/dev/null 2>&1; then
  STRACE_STATE="unavailable:not-on-path"
else
  mkdir -p "$WORK/stprobe"
  if ! strace "${STRACE_ARGS[@]}" -o "$WORK/stprobe/p" true > /dev/null 2>&1; then
    STRACE_STATE="unavailable:probe-failed"
  elif ! cat "$WORK"/stprobe/p.* 2>/dev/null | grep -q '^execve('; then
    STRACE_STATE="unavailable:no-execve-line"
  fi
fi

# ---- fixture -------------------------------------------------------------------
DA="$WORK/da" HOMEDIR="$WORK/home" PROJ="$WORK/proj"
mkdir -p "$DA/state" "$HOMEDIR" || _env_die "cannot build the fixture"
{
  for ((k = 1; k <= NPROJ; k++)); do
    mkdir -p "$PROJ/p$k/devdoc" "$PROJ/p$k/src" || exit 2
    printf '[project.p%d]\ndevdoc_dir = "%s"\nsource_dir = "%s"\n' "$k" "$PROJ/p$k/devdoc" "$PROJ/p$k/src"
    [ "$k" -eq 1 ] && printf 'session_rehydrate = true\n'
    printf '\n'
  done
} > "$DA/config.toml" || _env_die "cannot write the fixture config"
SRC="$PROJ/p1/src" ISSUE="$PROJ/p1/devdoc/Issue-1"
git -C "$SRC" init -q 2>/dev/null || _env_die "git init failed in $SRC"
printf 'active_issue = "Issue-1"\nissue_dir = "%s"\n' "$ISSUE" > "$DA/state/p1.toml"
printf 'active_project = "p1"\n' > "$DA/state/_active.toml"
mkdir -p "$WORK/pristine/Issue-1" || _env_die "cannot build the fixture"
sed -e 's/{{ISSUE_ID}}/Issue-1/' -e 's/{{CREATED_AT}}/2026-12-01T00:00:00+00:00/' \
    -E -e 's/^- \[ \]( +[0-9]\.)/- [x]\1/' \
    "$TREE/templates/checklist-standard.md" > "$WORK/pristine/Issue-1/checklist.md" \
  || _env_die "cannot write the fixture checklist"
grep -q '^- \[ \] 10\. quality' "$WORK/pristine/Issue-1/checklist.md" \
  || _env_die "the fixture checklist does not have step 10 (quality) next"
if [ -n "$LINES_N" ]; then
  _ck="$WORK/pristine/Issue-1/checklist.md"
  grep -q '^## Log' "$_ck" || _env_die "the fixture checklist has no ## Log heading to pad after"
  _have="$(($(wc -l < "$_ck")))"
  [ "$LINES_N" -ge "$_have" ] || _env_die "--lines $LINES_N is below the fixture checklist's own $_have lines"
  awk -v n="$((LINES_N - _have))" 'BEGIN {
    for (i = 1; i <= n; i++)
      printf "- 2026-12-01 10:00  implement: log line %d of the padded fixture, see #1290 — ok\n", i
  }' >> "$_ck" || _env_die "cannot pad the fixture checklist"
  if [ "$TAIL_REV" -eq 1 ]; then
    sed -e 's/{{N}}/2/' -E -e 's/^- \[ \]( +[0-9]\.)/- [x]\1/' "$TREE/templates/revision_block.md" >> "$_ck" \
      || _env_die "cannot append the revision block"
    [ "$(grep -c '^- \[ \] 10\. quality' "$_ck")" -eq 2 ] || _env_die "the revision block does not have step 10 (quality) next"
  fi
fi
printf '%s\n' '{"session_id":"bench","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls -la"}}' \
  > "$WORK/pretool.json"
printf '%s\n' '{"session_id":"bench","hook_event_name":"SessionStart","source":"startup"}' > "$WORK/session.json"

bench_unset_args
UNSET=("${BENCH_UNSET[@]}" -u PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT -u DEVAGENT_UNATTENDED)

# _argv <cmd> — sets ARGV (what to run) and STDIN (a file) for <cmd>
_argv() {
  STDIN=/dev/null
  case "$1" in
    next)              ARGV=(bash "$TREE/scripts/next.sh" p1) ;;
    next-issue)        ARGV=(bash "$TREE/scripts/next.sh" p1 Issue-1) ;;
    checklist-advance) ARGV=(bash "$TREE/scripts/checklist-advance.sh" "$ISSUE") ;;
    checklist-log)     ARGV=(bash "$TREE/scripts/checklist-log.sh" "$ISSUE" quality "bench log line") ;;
    checklist-mark)    ARGV=(bash "$TREE/scripts/checklist-mark.sh" "$ISSUE" 10 '~') ;;
    checklist-stuck)   ARGV=(bash "$TREE/scripts/checklist-stuck.sh" "$ISSUE" "bench stuck reason") ;;
    where)             ARGV=(bash "$TREE/scripts/where.sh" p1) ;;
    status)            ARGV=(bash "$TREE/scripts/status.sh") ;;
    hook-sessionstart) ARGV=(bash "$TREE/hooks/session-rehydrate.sh"); STDIN="$WORK/session.json" ;;
    hook-git-guard)    ARGV=(bash "$TREE/hooks/git-guard.sh"); STDIN="$WORK/pretool.json" ;;
    hook-active-pointer-guard) ARGV=(bash "$TREE/hooks/active-pointer-guard.sh"); STDIN="$WORK/pretool.json" ;;
    hook-commit-guard) ARGV=(bash "$TREE/hooks/commit-guard.sh"); STDIN="$WORK/pretool.json" ;;
  esac
}

# _run <cmd> <mode: plain|shim|strace|rank> — one run; sets RUN_RC RUN_OUT RUN_US
_run() {
  local c="$1" mode="$2" path="$PATH" t0 t1 pre=() extra=()
  _argv "$c"
  if ! { rm -rf "$ISSUE" && cp -R "$WORK/pristine/Issue-1" "$ISSUE"; }; then _env_die "cannot restore the issue folder"; fi
  case "$c" in hook-*) extra=(CLAUDE_PLUGIN_ROOT="$TREE") ;; esac
  case "$mode" in
    shim)   path="$WORK/shim:$PATH"; : > "$WORK/count.log"; : > "$WORK/awk.log" ;;
    strace) rm -rf "$WORK/st"; mkdir -p "$WORK/st"; pre=(strace "${STRACE_ARGS[@]}" -o "$WORK/st/p") ;;
    rank)   : > "$WORK/xtrace.log"
            # shellcheck disable=SC2016  # PS4 is expanded by the traced shells
            extra+=(SHELLOPTS=braceexpand:hashall:interactive-comments:xtrace BASH_XTRACEFD=77
                    PS4=$'+$BASHPID\t${BASH_SOURCE[0]##*/}:${FUNCNAME[0]:-main}\t') ;;
  esac
  t0="${EPOCHREALTIME//[.,]/}"
  if [ "$mode" = rank ]; then
    RUN_OUT="$(cd "$SRC" && env "${UNSET[@]}" DA_HOME="$DA" HOME="$HOMEDIR" PATH="$path" \
        "${extra[@]}" "${ARGV[@]}" 2>&1 < "$STDIN" 77>> "$WORK/xtrace.log")"
  else
    RUN_OUT="$(cd "$SRC" && env "${UNSET[@]}" DA_HOME="$DA" HOME="$HOMEDIR" PATH="$path" \
        "${extra[@]}" "${pre[@]}" "${ARGV[@]}" 2>&1 < "$STDIN")"
  fi
  RUN_RC=$?
  t1="${EPOCHREALTIME//[.,]/}"
  RUN_US=$((t1 - t0))
}

# _verdict <cmd> — rc 1 (with a message) unless the last run reached its pass
_verdict() {
  local ok=0
  case "$1" in
    next|next-issue)   [ "$RUN_RC" -eq 0 ] && [[ "$RUN_OUT" == *"→ Run /devagent:quality p1"* ]] && ok=1 ;;
    checklist-advance) [ "$RUN_RC" -eq 0 ] && [[ "$RUN_OUT" == *"now at step 11"* ]] && ok=1 ;;
    checklist-log)     [ "$RUN_RC" -eq 0 ] && awk '/^## Log/{f=1} f && /quality: bench log line$/{h=1} END{exit !h}' \
                           "$ISSUE/checklist.md" && ok=1 ;;
    checklist-mark)    [ "$RUN_RC" -eq 0 ] && [[ "$RUN_OUT" == *"step 10 → [~]"* ]] && ok=1 ;;
    checklist-stuck)   [ "$RUN_RC" -eq 0 ] && [[ "$RUN_OUT" == *"marked step 10 (quality) [!]"* ]] && ok=1 ;;
    where)             [ "$RUN_RC" -eq 0 ] && [[ "$RUN_OUT" == *"Current step: 10 (quality) [ ]"* ]] && ok=1 ;;
    status)            [ "$RUN_RC" -eq 0 ] && [[ "$RUN_OUT" == *"── p1 ──"* ]] && ok=1 ;;
    hook-*)            [ "$RUN_RC" -eq 0 ] && ok=1 ;;
  esac
  [ "$ok" -eq 1 ] && return 0
  echo "command-starts: $1 verdict check failed: rc $RUN_RC" >&2
  printf '%s\n' "$RUN_OUT" | sed 's/^/  | /' >&2
  return 1
}

# _strace_counts — "forks programs top" from the last strace run's files
_strace_counts() {
  local files=("$WORK"/st/p.*)
  [ -e "${files[0]}" ] || { echo "- - -"; return; }
  awk -v nfiles="${#files[@]}" '
    /^execve\(".*\) = 0$/ {
      p = $0; sub(/^execve\("/, "", p); sub(/".*/, "", p); sub(/.*\//, "", p)
      n++; c[p]++; if (!(p in seen)) { seen[p] = 1; o[++k] = p }
    }
    END {
      # top 5 by count, ties in first-seen order
      s = ""
      for (t = 1; t <= 5 && t <= k; t++) {
        best = 0
        for (i = 1; i <= k; i++) if (!(o[i] in used) && (best == 0 || c[o[i]] > c[o[best]])) best = i
        used[o[best]] = 1; s = s (t > 1 ? "," : "") o[best] ":" c[o[best]]
      }
      printf "%d %d %s\n", nfiles - 1, n, (s == "" ? "-" : s)
    }' "${files[@]}"
}

# _rank_line <cmd> — the subshells of the last rank run, by file:function
_rank_line() {
  awk -F'\t' -v cmd="$1" '
    /^\+/ {
      pid = $1; sub(/^\++/, "", pid)
      if (pid !~ /^[0-9]+$/ || NF < 2) next
      if (root == "") root = pid
      if (pid == root || (pid in seen)) next
      seen[pid] = 1; w = $2
      c[w]++; if (!(w in first)) { first[w] = 1; o[++k] = w }
    }
    END {
      s = ""
      for (t = 1; t <= 8 && t <= k; t++) {
        best = 0
        for (i = 1; i <= k; i++) if (!(o[i] in used) && (best == 0 || c[o[i]] > c[o[best]])) best = i
        used[o[best]] = 1; s = s (t > 1 ? "," : "") o[best] "=" c[o[best]]
      }
      printf "rank cmd=%s %s\n", cmd, (s == "" ? "-" : s)
    }' "$WORK/xtrace.log"
}

python3_spawn_log_install "$WORK/shim" "$WORK/count.log" || _env_die "cannot install the python3 spawn log"
REAL_AWK="$(command -v awk 2>/dev/null)" || REAL_AWK=""
case "$REAL_AWK" in /*) : ;; *) _env_die "awk resolves to '$REAL_AWK', not an absolute path" ;; esac
printf '#!/usr/bin/env bash\necho awk >> %q\nexec %q "$@"\n' "$WORK/awk.log" "$REAL_AWK" > "$WORK/shim/awk" \
  && chmod +x "$WORK/shim/awk" || _env_die "cannot install the awk spawn log"

printf '# command-starts label=%s tree=%s host=%s bash=%s python3=%s strace=%s reps=%s date=%s pins=TZ=%s,LC_ALL=%s,GIT_CONFIG_GLOBAL=%s,GIT_CONFIG_SYSTEM=%s%s\n' \
  "$LABEL" "$TREE" "$(uname -sr)" "$BASH_VERSION" "$PY_VER" "$STRACE_STATE" \
  "$([ "$COUNT_ONLY" -eq 1 ] && echo 0 || echo "$REPS")" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  "${TZ:-}" "${LC_ALL:-}" "${GIT_CONFIG_GLOBAL:-}" "${GIT_CONFIG_SYSTEM:-}" \
  "${LINES_N:+ lines=$LINES_N}$([ "$TAIL_REV" -eq 0 ] || echo ' tail-revision=1')"

rc=0
for c in "${CMDS[@]}"; do
  _run "$c" shim
  _verdict "$c" || { rc=1; continue; }
  read -r py verbs <<< "$(bench_count_py "$WORK/count.log" 0)"
  awks="$(($(wc -l < "$WORK/awk.log")))"
  forks=- programs=- top=-
  if [ "$STRACE_STATE" = linux ]; then
    _run "$c" strace
    _verdict "$c" || { rc=1; continue; }
    read -r forks programs top <<< "$(_strace_counts)"
  fi
  rankline=""
  if [ "$RANK" -eq 1 ]; then
    _run "$c" rank
    _verdict "$c" || { rc=1; continue; }
    rankline="$(_rank_line "$c")"
  fi
  timing="ms_median=- ms_spread=- ms_min=- ms_max=-"
  if [ "$COUNT_ONLY" -eq 0 ]; then
    t=()
    for ((r = 1; r <= REPS; r++)); do
      _run "$c" plain
      _verdict "$c" || { rc=1; continue 2; }
      t+=("$RUN_US")
    done
    read -r med spr min max <<< "$(bench_stats "${t[@]}")"
    timing="ms_median=$med ms_spread=$spr ms_min=$min ms_max=$max"
  fi
  printf 'cmd=%s projects=%s py=%s verbs=%s forks=%s programs=%s top=%s awk=%s %s\n' \
    "$c" "$NPROJ" "$py" "$verbs" "$forks" "$programs" "$top" "$awks" "$timing"
  [ -z "$rankline" ] || printf '%s\n' "$rankline"
done
exit "$rc"
