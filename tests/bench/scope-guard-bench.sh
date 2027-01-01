#!/usr/bin/env bash
# tests/bench/scope-guard-bench.sh — #664: the #572 scope guard's cost, per leg.
#
# usage: scope-guard-bench.sh [--tree DIR] [--label TEXT] [--projects N[,N…]]
#                             [--reps R] [--count-only]
#
# Builds its own fixture (a temporary DA_HOME holding N configured projects
# p01..pNN, each with an existing source_dir; the pointer on p01; state files
# naming an active issue for p01 and p02; p01 and p02 one-commit repositories,
# each with a linked worktree outside its source_dir), removed on exit. The operator's
# ~/.claude/devagent is never read. For each N it runs six legs, each in a
# fresh `env -u <pins> bash` that sources DIR's scripts/lib and calls only its
# public functions (so the same bench measures a baseline tree):
#   fast         cwd src/p01/sub   pointer → p01; the fast path decides
#   undecidable  cwd outside every source_dir; the guard warns
#   mismatch     cwd src/p02       pointer → p01; the guard dies
#   arg          cwd src/p02       project passed as `p01` (FROM=arg control)
#   worktree     cwd adhoc/p01     pointer → p01; a worktree of p01, silent (#658)
#   wt-mismatch  cwd adhoc/p02     pointer → p01; a worktree of p02, the guard dies
# A run is: active_resolve_project_try, `@enter`, active_guard_scope (bare),
# `@return`, then one read of the resolved project's source_dir. Each run's
# verdict is checked (rc and the SCOPE MISMATCH / could NOT be cross-checked
# tokens); a wrong verdict is rc 1, naming the leg and the token. The two worktree
# legs run last: on a tree without #658 the other four rows still print, and the run
# then stops with rc 1 at leg=worktree.
#
# Passes: ONE counting run per leg with the python3 spawn log
# (tests/lib/python3-spawn-log.bash) first on PATH, then R timed runs per leg
# WITHOUT it — the shim's own bash startup would inflate the time.
#   guard_spawns   py lines between @enter and @return (or @exit, when it died)
#   guard_git_spawns  git calls between the same marks, through a DEVAGENT_GIT
#                  wrapper that only the counting run uses
#   script_spawns  every py line of the run (resolve + guard + the read)
#   verbs          the _toml.py verbs of the guard_spawns lines, verb:count
#   guard_ms_*     the guard's elapsed time, median ± (max-min)/2, min, max
#   proc_ms_median the whole harness process, as the bench sees it
# Timing fields print `-` under --count-only (reps=0: no timed run is made).
#
# Defaults: DIR = the repo holding this bench; label = `git -C DIR rev-parse
# HEAD` when DIR is a git top level with a clean status, else `unversioned`;
# 9 projects; 5 reps. Needs bash >= 5 (EPOCHREALTIME).
# rc 0 ok; rc 1 a leg's verdict was wrong; rc 2 usage or environment.
#
# Re-run by #661 when it lands (it changes how often or how expensively the slow
# legs fire); #658 re-ran it.

set -uo pipefail

_usage() {
  echo "usage: scope-guard-bench.sh [--tree DIR] [--label TEXT] [--projects N[,N…]] [--reps R] [--count-only]" >&2
  exit 2
}
_env_die() { echo "scope-guard-bench: $*" >&2; exit 2; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(cd "$HERE/../.." && pwd)"
LABEL="" PROJECTS="9" REPS=5 COUNT_ONLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --tree)       [ $# -ge 2 ] || _usage; TREE="$2"; shift 2 ;;
    --label)      [ $# -ge 2 ] || _usage; LABEL="$2"; shift 2 ;;
    --projects)   [ $# -ge 2 ] || _usage; PROJECTS="$2"; shift 2 ;;
    --reps)       [ $# -ge 2 ] || _usage; REPS="$2"; shift 2 ;;
    --count-only) COUNT_ONLY=1; shift ;;
    -h|--help)    _usage ;;
    *)            echo "scope-guard-bench: unknown argument '$1'" >&2; _usage ;;
  esac
done

[[ "$REPS" =~ ^[0-9]+$ ]] || _env_die "--reps must be a whole number (got '$REPS')"
if [ "$COUNT_ONLY" -eq 0 ] && [ "$REPS" -lt 5 ]; then
  _env_die "--reps must be at least 5 for timed runs (got $REPS); use --count-only for counts alone"
fi
IFS=',' read -r -a NS <<< "$PROJECTS"
[ "${#NS[@]}" -gt 0 ] || _env_die "--projects needs at least one N"
for n in "${NS[@]}"; do
  [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 2 ] || _env_die "--projects: each N must be a whole number >= 2 (got '$n')"
done
for n in "${!NS[@]}"; do NS[$n]=$((10#${NS[$n]})); done   # "08" is eight, not an octal error
[ -n "${EPOCHREALTIME:-}" ] || _env_die "needs bash >= 5 for EPOCHREALTIME (this is bash ${BASH_VERSION})"
[ -d "$TREE" ] || _env_die "--tree '$TREE' is not a directory"
TREE="$(cd "$TREE" && pwd)"
[ -f "$TREE/scripts/lib/active.sh" ] || _env_die "--tree '$TREE' has no scripts/lib/active.sh"

# shellcheck source=../lib/python3-spawn-log.bash
. "$HERE/../lib/python3-spawn-log.bash"
REAL_PY="$(command -v python3 2>/dev/null)" || REAL_PY=""
case "$REAL_PY" in /*) : ;; *) _env_die "python3 resolves to '$REAL_PY', not an absolute path" ;; esac
PY_VER="$("$REAL_PY" -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])')" \
  || _env_die "cannot run $REAL_PY"

if [ -z "$LABEL" ]; then
  LABEL="unversioned"
  _top="$(git -C "$TREE" rev-parse --show-toplevel 2>/dev/null)" || _top=""
  if [ -n "$_top" ] && [ "$_top" -ef "$TREE" ] \
     && [ -z "$(git -C "$TREE" status --porcelain 2>/dev/null)" ]; then
    LABEL="$(git -C "$TREE" rev-parse HEAD)"
  fi
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/scope-guard-bench.XXXXXX")" || _env_die "mktemp failed"
trap 'rm -rf "$WORK"' EXIT

# The harness: one guard call in a fresh shell. argv: tree log project-arg.
cat > "$WORK/harness.sh" <<'HARNESS'
TREE="$1"; LOG="$2"; ARG="$3"
LIB="$TREE/scripts/lib"
. "$LIB/paths.sh"; . "$LIB/io.sh"; . "$LIB/config.sh"; . "$LIB/state.sh"; . "$LIB/active.sh"
_t0="" _t1=""
_bench_exit() {
  local now="${EPOCHREALTIME//[.,]/}"
  printf '@exit\t%s\n' "$(( ${_t1:-$now} - ${_t0:-$now} ))" >> "$LOG"
}
trap _bench_exit EXIT
active_resolve_project_try "$ARG" || { echo "bench-harness: resolve failed" >&2; exit 3; }
printf '@enter\n' >> "$LOG"
_t0="${EPOCHREALTIME//[.,]/}"
active_guard_scope bench
_t1="${EPOCHREALTIME//[.,]/}"
printf '@return\n' >> "$LOG"
config_get_project_field "$ACTIVE_RESOLVED_PROJECT" source_dir >/dev/null 2>&1 || true
HARNESS

# _fixture <N> — a fresh DA_HOME with N projects under $WORK/n<N>
_fixture() {
  local n="$1" root="$WORK/n$1" i name
  mkdir -p "$root/home/state" "$root/outside"
  : > "$root/home/config.toml"
  for ((i = 1; i <= n; i++)); do
    printf -v name 'p%02d' "$i"
    mkdir -p "$root/src/$name"
    printf '[project.%s]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n\n' \
      "$name" "$root/src/$name" "$root/devdoc/$name" >> "$root/home/config.toml"
  done
  mkdir -p "$root/src/p01/sub"
  for name in p01 p02; do
    { git -C "$root/src/$name" init -q \
      && git -C "$root/src/$name" -c user.name=bench -c user.email=bench@example.com \
           -c commit.gpgsign=false commit -q --allow-empty -m init \
      && git -C "$root/src/$name" worktree add -q --detach "$root/adhoc/$name"; } \
      || _env_die "cannot build the $name worktree fixture"
  done
  printf 'active_issue = "Issue-1"\n' > "$root/home/state/p01.toml"
  printf 'active_issue = "Issue-2"\n' > "$root/home/state/p02.toml"
  printf 'active_project = "p01"\n' > "$root/home/state/_active.toml"
}

# _run <N> <leg> <log> <shim:0|1> — one harness run; sets RUN_RC RUN_OUT RUN_US
_run() {
  local n="$1" leg="$2" log="$3" shim="$4" root="$WORK/n$1" cwd arg="" path="$PATH" git=git t0 t1
  case "$leg" in
    fast)        cwd="$root/src/p01/sub" ;;
    undecidable) cwd="$root/outside" ;;
    mismatch)    cwd="$root/src/p02" ;;
    arg)         cwd="$root/src/p02"; arg="p01" ;;
    worktree)    cwd="$root/adhoc/p01" ;;
    wt-mismatch) cwd="$root/adhoc/p02" ;;
  esac
  [ "$shim" -eq 1 ] && { path="$WORK/shim:$PATH"; git="$WORK/git-logged"; }
  : > "$log"
  t0="${EPOCHREALTIME//[.,]/}"
  RUN_OUT="$(cd "$cwd" && env -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_ACTIVE_ISSUE \
      -u DEVAGENT_SCOPE_GUARD_OVERRIDE -u DEVAGENT_UNATTENDED \
      DA_HOME="$root/home" PATH="$path" DEVAGENT_GIT="$git" \
      bash "$WORK/harness.sh" "$TREE" "$log" "$arg" 2>&1)"
  RUN_RC=$?
  t1="${EPOCHREALTIME//[.,]/}"
  RUN_US=$((t1 - t0))
}

# _verdict <N> <leg> — rc 1 (with a message) unless the last run's verdict is the leg's
_verdict() {
  local n="$1" leg="$2" miss=""
  case "$leg" in
    mismatch|wt-mismatch)
      [ "$RUN_RC" -ne 0 ] || miss="a nonzero exit"
      [[ "$RUN_OUT" == *"SCOPE MISMATCH"* ]] || miss="${miss:+$miss and }'SCOPE MISMATCH'" ;;
    undecidable)
      [ "$RUN_RC" -eq 0 ] || miss="rc 0 (got $RUN_RC)"
      [[ "$RUN_OUT" == *"could NOT be cross-checked"* ]] || miss="${miss:+$miss and }'could NOT be cross-checked'" ;;
    *)
      [ "$RUN_RC" -eq 0 ] || miss="rc 0 (got $RUN_RC)"
      [[ "$RUN_OUT" != *"SCOPE MISMATCH"* ]] || miss="${miss:+$miss and }the absence of 'SCOPE MISMATCH'"
      [[ "$RUN_OUT" != *"could NOT be cross-checked"* ]] || miss="${miss:+$miss and }the absence of 'could NOT be cross-checked'" ;;
  esac
  [ -z "$miss" ] && return 0
  echo "scope-guard-bench: projects=$n leg=$leg: verdict check failed: missing $miss" >&2
  printf '%s\n' "$RUN_OUT" | sed 's/^/  | /' >&2
  return 1
}

# _stats <values…> (µs) — "median spread min max" in ms, one decimal
_stats() {
  printf '%s\n' "$@" | sort -n | awk '
    { v[NR] = $1 }
    END {
      if (NR % 2) med = v[(NR + 1) / 2]; else med = (v[NR / 2] + v[NR / 2 + 1]) / 2
      printf "%.1f %.1f %.1f %.1f\n", med / 1000, (v[NR] - v[1]) / 2000, v[1] / 1000, v[NR] / 1000
    }'
}

python3_spawn_log_install "$WORK/shim" "$WORK/count.log" || _env_die "cannot install the python3 spawn log"
printf '#!/bin/sh\nprintf "git\\n" >> "%s"\nexec git "$@"\n' "$WORK/count.log" > "$WORK/git-logged" \
  && chmod +x "$WORK/git-logged" || _env_die "cannot install the git spawn log"

printf '# scope-guard-bench label=%s tree=%s host=%s bash=%s python3=%s reps=%s date=%s\n' \
  "$LABEL" "$TREE" "$(uname -sr)" "$BASH_VERSION" "$PY_VER" \
  "$([ "$COUNT_ONLY" -eq 1 ] && echo 0 || echo "$REPS")" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"

for n in "${NS[@]}"; do
  _fixture "$n"
  for leg in fast undecidable mismatch arg worktree wt-mismatch; do
    from=pointer; [ "$leg" = arg ] && from=arg

    _run "$n" "$leg" "$WORK/count.log" 1
    _verdict "$n" "$leg" || exit 1
    guard="$(awk '/^@enter$/ {on = 1; next} /^@(return|exit)/ {on = 0} on && /^py\t/ {c++} END {print c + 0}' "$WORK/count.log")"
    gits="$(awk '/^@enter$/ {on = 1; next} /^@(return|exit)/ {on = 0} on && /^git$/ {c++} END {print c + 0}' "$WORK/count.log")"
    script="$(grep -c "^py$(printf '\t')" "$WORK/count.log")"
    verbs="$(awk -F'\t' '/^@enter$/ {on = 1; next} /^@(return|exit)/ {on = 0}
                         on && $1 == "py" {c[$3]++; if (!($3 in seen)) {seen[$3] = 1; o[++k] = $3}}
                         END {for (i = 1; i <= k; i++) printf "%s%s:%d", (i > 1 ? "," : ""), o[i], c[o[i]]}' \
             "$WORK/count.log")"

    timing="guard_ms_median=- guard_ms_spread=- guard_ms_min=- guard_ms_max=- proc_ms_median=-"
    if [ "$COUNT_ONLY" -eq 0 ]; then
      g=() p=()
      for ((r = 1; r <= REPS; r++)); do
        _run "$n" "$leg" "$WORK/time.log" 0
        _verdict "$n" "$leg" || exit 1
        g+=("$(sed -n 's/^@exit\t//p' "$WORK/time.log")")
        p+=("$RUN_US")
      done
      read -r gmed gspr gmin gmax <<< "$(_stats "${g[@]}")"
      read -r pmed _ <<< "$(_stats "${p[@]}")"
      timing="guard_ms_median=$gmed guard_ms_spread=$gspr guard_ms_min=$gmin guard_ms_max=$gmax proc_ms_median=$pmed"
    fi
    printf 'projects=%s leg=%s from=%s guard_spawns=%s guard_git_spawns=%s script_spawns=%s verbs=%s %s\n' \
      "$n" "$leg" "$from" "$guard" "$gits" "$script" "${verbs:--}" "$timing"
  done
done
