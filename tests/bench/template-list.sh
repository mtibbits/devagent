#!/usr/bin/env bash
# tests/bench/template-list.sh — #795: `template.sh list`'s python3 spawns and
# wall time.
#
# usage: template-list.sh [--tree DIR] [--label TEXT] [--reps R] [--count-only]
#
# Builds its own fixture (a temporary DA_HOME and HOME, removed on exit) with
# one project, `bench`: a devdoc_dir holding templates/epic_template.md, one
# absolute and one relative existing [project.bench.paths] override, and an
# absolute, non-empty global [paths] potholes_workflow. The operator's
# ~/.claude/devagent is never read. Every run is
#   env -u DEVAGENT_ROOT -u <test seams> DA_HOME=… HOME=… \
#     bash DIR/scripts/template.sh --project bench list
# so the same bench measures a baseline tree. At the base (fe1072cc) that
# fixture makes 59 spawns: 1 + 2 for the two overrides (an override that
# resolves skips the devdoc read; the relative one reads devdoc_dir), 26 × 2
# for the other keys, and 4 for the potholes_workflow row.
# A run's verdict is rc 0 and a last line `potholes_workflow layer=workflow …`;
# a wrong verdict is rc 1.
#
# Passes: ONE counting run with the python3 spawn log
# (tests/lib/python3-spawn-log.bash) first on PATH, then R timed runs WITHOUT
# it (the shim's own bash startup would inflate the time).
#   spawns     the counting run's python3 spawns
#   verbs      their _toml.py verbs, verb:count, in first-seen order
#   list_ms_*  the whole `bash template.sh … list` process: median,
#              (max-min)/2, min, max, in ms
# Timing fields print `-` under --count-only (reps=0: no timed run is made).
#
# Defaults: DIR = the repo holding this bench; label = `git -C DIR rev-parse
# HEAD` when DIR is a git top level with a clean status, else `unversioned`;
# 5 reps. Needs bash >= 5 (EPOCHREALTIME). Measure in Git Bash on an idle host
# (no WSL distro running, no suite): that is the slow host this bench is for.
# rc 0 ok; rc 1 a run's verdict was wrong; rc 2 usage or environment.

set -uo pipefail

_usage() {
  echo "usage: template-list.sh [--tree DIR] [--label TEXT] [--reps R] [--count-only]" >&2
  exit 2
}
_env_die() { echo "template-list-bench: $*" >&2; exit 2; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(cd "$HERE/../.." && pwd)"
LABEL="" REPS=5 COUNT_ONLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --tree)       [ $# -ge 2 ] || _usage; TREE="$2"; shift 2 ;;
    --label)      [ $# -ge 2 ] || _usage; LABEL="$2"; shift 2 ;;
    --reps)       [ $# -ge 2 ] || _usage; REPS="$2"; shift 2 ;;
    --count-only) COUNT_ONLY=1; shift ;;
    -h|--help)    _usage ;;
    *)            echo "template-list-bench: unknown argument '$1'" >&2; _usage ;;
  esac
done

[[ "$REPS" =~ ^[0-9]+$ ]] || _env_die "--reps must be a whole number (got '$REPS')"
REPS=$((10#$REPS))   # "08" is eight, not an octal error
if [ "$COUNT_ONLY" -eq 0 ] && [ "$REPS" -lt 5 ]; then
  _env_die "--reps must be at least 5 for timed runs (got $REPS); use --count-only for the count alone"
fi
[ -n "${EPOCHREALTIME:-}" ] || _env_die "needs bash >= 5 for EPOCHREALTIME (this is bash ${BASH_VERSION})"
[ -d "$TREE" ] || _env_die "--tree '$TREE' is not a directory"
TREE="$(cd "$TREE" && pwd)"
[ -f "$TREE/scripts/template.sh" ] || _env_die "--tree '$TREE' has no scripts/template.sh"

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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/template-list-bench.XXXXXX")" || _env_die "mktemp failed"
trap 'rm -rf "$WORK"' EXIT

FX="$WORK/fx"
mkdir -p "$FX/home" "$FX/devdoc/templates" "$FX/devdoc/rel" "$FX/abs" || _env_die "cannot build the fixture"
printf '# epic (devdoc layer)\n' > "$FX/devdoc/templates/epic_template.md"
printf '# coding standards (absolute override)\n' > "$FX/abs/coding_standards.md"
printf '# commit (relative override)\n' > "$FX/devdoc/rel/commit.md"
printf '# WF\n' > "$FX/wf.md"
{
  printf '[project.bench]\ndevdoc_dir = "%s/devdoc"\n\n' "$FX"
  printf '[project.bench.paths]\ncoding_standards = "%s/abs/coding_standards.md"\n' "$FX"
  printf 'commit_template = "rel/commit.md"\n\n'
  printf '[paths]\npotholes_workflow = "%s/wf.md"\n' "$FX"
} > "$FX/config.toml"

# every test seam off: each value is read through the fixture's config
UNSET=(-u DEVAGENT_ROOT -u DEVAGENT_TEST_DEVDOC -u DEVAGENT_REPO_ROOT
       -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_PLUGIN_TEMPLATES)
for _n in $(compgen -e TEMPLATE_PATHS_OVERRIDE_); do UNSET+=(-u "$_n"); done

# _run <shim:0|1> — one list run; sets RUN_RC RUN_OUT RUN_US
_run() {
  local path="$PATH" t0 t1
  [ "$1" -eq 1 ] && path="$WORK/shim:$PATH"
  : > "$WORK/count.log"
  t0="${EPOCHREALTIME//[.,]/}"
  RUN_OUT="$(env "${UNSET[@]}" DA_HOME="$FX" HOME="$FX/home" PATH="$path" \
      bash "$TREE/scripts/template.sh" --project bench list 2>&1 < /dev/null)"
  RUN_RC=$?
  t1="${EPOCHREALTIME//[.,]/}"
  RUN_US=$((t1 - t0))
}

# _verdict — rc 1 (with a message) unless the last run listed the workflow row
_verdict() {
  local last="${RUN_OUT##*$'\n'}"
  if [ "$RUN_RC" -eq 0 ] && [[ "$last" =~ ^potholes_workflow\ +layer=workflow\  ]]; then
    return 0
  fi
  echo "template-list-bench: verdict check failed: rc $RUN_RC, last line '$last'" >&2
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

printf '# template-list-bench label=%s tree=%s host=%s bash=%s python3=%s reps=%s date=%s\n' \
  "$LABEL" "$TREE" "$(uname -sr)" "$BASH_VERSION" "$PY_VER" \
  "$([ "$COUNT_ONLY" -eq 1 ] && echo 0 || echo "$REPS")" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"

_run 1
_verdict || exit 1
spawns="$(grep -c "^py$(printf '\t')" "$WORK/count.log")"
verbs="$(awk -F'\t' '$1 == "py" {c[$3]++; if (!($3 in seen)) {seen[$3] = 1; o[++k] = $3}}
                     END {for (i = 1; i <= k; i++) printf "%s%s:%d", (i > 1 ? "," : ""), o[i], c[o[i]]}' \
         "$WORK/count.log")"

timing="list_ms_median=- list_ms_spread=- list_ms_min=- list_ms_max=-"
if [ "$COUNT_ONLY" -eq 0 ]; then
  t=()
  for ((r = 1; r <= REPS; r++)); do
    _run 0
    _verdict || exit 1
    t+=("$RUN_US")
  done
  read -r med spr min max <<< "$(_stats "${t[@]}")"
  timing="list_ms_median=$med list_ms_spread=$spr list_ms_min=$min list_ms_max=$max"
fi
printf 'spawns=%s verbs=%s %s\n' "$spawns" "${verbs:--}" "$timing"
