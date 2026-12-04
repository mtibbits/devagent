#!/usr/bin/env bash
# tests/bench/config-reads.sh — #1046: python3 starts and wall time of the three
# config-heavy paths: the in-scope trust entry check, one landed GitHub
# transition, and portfolio.sh before portfolio.py.
#
# usage: config-reads.sh [--path trust|trust-devdoc|transition|portfolio|all]
#        [--projects N] [--tree DIR] [--label TEXT] [--reps R] [--count-only]
#
# Prints a header line, then one line per path:
#   path=<p> projects=<N> spawns=<n> verbs=<script>:<verb>:<count>,… ms_median=<m> ms_spread=<s> ms_min=<a> ms_max=<b>
#   spawns   the counting run's python3 starts (portfolio: the lines before the
#            first one naming scripts/lib/portfolio.py)
#   verbs    those starts as <script>:<verb>:<count>, first-seen order; <script>
#            is the basename of the first *.py argument minus .py, <verb> the
#            argument after it
#   ms_*     R timed runs WITHOUT the spawn log (its own bash startup would
#            inflate the time): median, (max - min) / 2, min, max, in ms; `-`
#            under --count-only
#
# Paths (each a fresh bash that sources DIR's libraries, so the same bench
# measures a baseline tree):
#   trust         trust_entry_check bench p1            verdict rc 0, TRUST_IN_SCOPE=1
#   trust-devdoc  trust_entry_check_devdoc bench <p1 devdoc>   same verdict
#   transition    transition_route p1 Issue-7, then transition_fire bench p1
#                 Issue-7 on_ship … through DIR's real github.sh and a gh stub
#                 verdict TRANSITION_OUTCOME=landed and one `issue edit` call
#   portfolio     bash DIR/scripts/portfolio.sh --ready     verdict rc 0
#
# Fixture (a temporary root, removed on exit; the operator's config is never
# read): DA_HOME=<root>/da and HOME=<root>/home are siblings, so HOME (where the
# user-level trust policy lives) is never under DA_HOME, the tree, a project
# dir or a <source_dir>-wt: the loader refuses a policy under a forbid root.
# N projects p1…pN, each with devdoc_dir, source_dir and a state file holding a
# [parked] table. p1 also has issue_source (github, acme/widgets),
# issue_source_fork (github, mtibbits/widgets), permissions.transition_issue =
# true, github_labels for the three stages and a step_models table. The policy
# scopes github:github.com/acme/widgets with worker github:1001 and
# screen_model = "off" (required since #1263). The trust paths use a stub
# backend dir whose github.sh answers whoami with 1001; TRUST_SYSTEM_DIRS is
# reassigned after sourcing, so no host policy is read.
#
# Every run starts from `env` with these unset (B8: an ambient value would
# change what a path reads): GH_HOST, DEVAGENT_ISSUE_BACKEND_DIR, every
# DEVAGENT_*_ON_* stage override set in the caller, DEVAGENT_ROOT,
# DEVAGENT_TEST_DEVDOC, DEVAGENT_REPO_ROOT, DEVAGENT_ACTIVE_PROJECT,
# DEVAGENT_ACTIVE_ISSUE, DEVAGENT_PLUGIN_TEMPLATES; then it sets only its own.
#
# Defaults: --path all, --projects 13, DIR = the repo holding this bench,
# label = `git -C DIR rev-parse HEAD` when DIR is a git top level with a clean
# status, else `unversioned`; 5 reps. Needs bash >= 5 (EPOCHREALTIME). Time in
# Git Bash on an idle host (no WSL suite running).
# rc 0 ok; rc 1 a run's verdict was wrong; rc 2 usage or environment.

set -uo pipefail

_usage() {
  echo "usage: config-reads.sh [--path trust|trust-devdoc|transition|portfolio|all] [--projects N] [--tree DIR] [--label TEXT] [--reps R] [--count-only]" >&2
  exit 2
}
_env_die() { echo "config-reads-bench: $*" >&2; exit 2; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(cd "$HERE/../.." && pwd)"
LABEL="" REPS=5 COUNT_ONLY=0 WHICH=all NPROJ=13
while [ $# -gt 0 ]; do
  case "$1" in
    --path)       [ $# -ge 2 ] || _usage; WHICH="$2"; shift 2 ;;
    --projects)   [ $# -ge 2 ] || _usage; NPROJ="$2"; shift 2 ;;
    --tree)       [ $# -ge 2 ] || _usage; TREE="$2"; shift 2 ;;
    --label)      [ $# -ge 2 ] || _usage; LABEL="$2"; shift 2 ;;
    --reps)       [ $# -ge 2 ] || _usage; REPS="$2"; shift 2 ;;
    --count-only) COUNT_ONLY=1; shift ;;
    -h|--help)    _usage ;;
    *)            echo "config-reads-bench: unknown argument '$1'" >&2; _usage ;;
  esac
done

case "$WHICH" in
  all)                                   PATHS=(trust trust-devdoc transition portfolio) ;;
  trust|trust-devdoc|transition|portfolio) PATHS=("$WHICH") ;;
  *) echo "config-reads-bench: unknown --path '$WHICH'" >&2; _usage ;;
esac
[[ "$NPROJ" =~ ^[0-9]+$ ]] || _env_die "--projects must be a whole number (got '$NPROJ')"
NPROJ=$((10#$NPROJ))
[ "$NPROJ" -ge 1 ] || _env_die "--projects must be at least 1"
[[ "$REPS" =~ ^[0-9]+$ ]] || _env_die "--reps must be a whole number (got '$REPS')"
REPS=$((10#$REPS))   # "08" is eight, not an octal error
if [ "$COUNT_ONLY" -eq 0 ] && [ "$REPS" -lt 5 ]; then
  _env_die "--reps must be at least 5 for timed runs (got $REPS); use --count-only for the count alone"
fi
[ -n "${EPOCHREALTIME:-}" ] || _env_die "needs bash >= 5 for EPOCHREALTIME (this is bash ${BASH_VERSION})"
[ -d "$TREE" ] || _env_die "--tree '$TREE' is not a directory"
TREE="$(cd "$TREE" && pwd)"
for _f in scripts/lib/trust.sh scripts/lib/transition.sh scripts/portfolio.sh scripts/issue/github.sh; do
  [ -f "$TREE/$_f" ] || _env_die "--tree '$TREE' has no $_f"
done
command -v jq >/dev/null 2>&1 || _env_die "jq is not on PATH (github.sh's transition needs it)"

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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/config-reads-bench.XXXXXX")" || _env_die "mktemp failed"
trap 'rm -rf "$WORK"' EXIT
WORK="$(cd "$WORK" && pwd)"

# ---- fixture -------------------------------------------------------------------
DA="$WORK/da" HOMEDIR="$WORK/home" PROJ="$WORK/proj"
mkdir -p "$DA/state" "$HOMEDIR/.config/devagent/trust" "$WORK/nosys" "$WORK/trustbk" "$WORK/ghbin" \
  || _env_die "cannot build the fixture"
{
  for ((k = 1; k <= NPROJ; k++)); do
    mkdir -p "$PROJ/p$k/devdoc" "$PROJ/p$k/src" || exit 2
    printf '[project.p%d]\ndevdoc_dir = "%s"\nsource_dir = "%s"\n\n' "$k" "$PROJ/p$k/devdoc" "$PROJ/p$k/src"
    printf '[parked]\nIssue-%d = true\n' "$k" > "$DA/state/p$k.toml"
  done
  printf '[project.p1.issue_source]\nbackend = "github"\nrepo = "acme/widgets"\n\n'
  printf '[project.p1.issue_source_fork]\nbackend = "github"\nrepo = "mtibbits/widgets"\n\n'
  printf '[project.p1.permissions]\ntransition_issue = true\n\n'
  printf '[project.p1.github_labels]\non_draft_start = "in-progress"\non_ship = "in-review"\non_merge = "done"\n\n'
  printf '[project.p1.step_models]\nthinking = "fable"\nchecking = "opus"\ndefault = "sonnet"\n'
} > "$DA/config.toml" || _env_die "cannot write the fixture config"
printf '%s\n' 'approval = { kind = "label", id = "LA_ready" }' 'screen_model = "off"' \
  'scopes = ["github:github.com/acme/widgets"]' 'worker_identities = ["github:1001"]' \
  > "$HOMEDIR/.config/devagent/trust/policy.toml"

# the trust paths' backend: whoami answers 1001, nothing else is served
printf '%s\n' '#!/usr/bin/env bash' 'case "${1:-}" in whoami) echo 1001 ;; *) exit 2 ;; esac' \
  > "$WORK/trustbk/github.sh"
# the transition path's gh: the issue carries in-progress; every label exists;
# an edit succeeds. Each call is logged to $BENCH_GH_LOG.
# shellcheck disable=SC2016  # the stub's own lines, expanded when it runs
printf '%s\n' '#!/usr/bin/env bash' \
  'printf "%s\n" "$*" >> "$BENCH_GH_LOG"' \
  'case "${1:-} ${2:-}" in' \
  '  "issue view") echo "{\"labels\":[{\"name\":\"in-progress\"}]}" ;;' \
  '  "label list") s=""; while [ $# -gt 0 ]; do [ "$1" = --search ] && s="${2:-}"; shift; done' \
  '                printf "[{\"name\":\"%s\"}]\n" "$s" ;;' \
  '  "issue edit") ;;' \
  '  *) exit 1 ;;' \
  'esac' > "$WORK/ghbin/gh"
chmod +x "$WORK/trustbk/github.sh" "$WORK/ghbin/gh"

# drivers: $1 = the tree; libraries sourced as an entry point sources them
_driver_head() {
  printf '%s\n' 'set -euo pipefail' 'T="$1"' \
    'source "$T/scripts/lib/paths.sh"' 'source "$T/scripts/lib/io.sh"' \
    'source "$T/scripts/lib/config.sh"' 'source "$T/scripts/lib/transition.sh"'
}
{ _driver_head
  printf '%s\n' 'source "$T/scripts/lib/trust.sh"' "TRUST_SYSTEM_DIRS=(\"$WORK/nosys\")" \
    'trust_entry_check bench p1' 'echo "TRUST_IN_SCOPE=$TRUST_IN_SCOPE"'
} > "$WORK/drv-trust.sh"
{ _driver_head
  printf '%s\n' 'source "$T/scripts/lib/trust.sh"' "TRUST_SYSTEM_DIRS=(\"$WORK/nosys\")" \
    "trust_entry_check_devdoc bench \"$PROJ/p1/devdoc\"" 'echo "TRUST_IN_SCOPE=$TRUST_IN_SCOPE"'
} > "$WORK/drv-trust-devdoc.sh"
{ _driver_head
  printf '%s\n' 'transition_route p1 Issue-7' \
    'transition_fire bench p1 Issue-7 on_ship "$TR_BACKEND" "$TR_REPO" "$TR_NUM"' \
    'echo "TRANSITION_OUTCOME=$TRANSITION_OUTCOME"'
} > "$WORK/drv-transition.sh"

# the env every run starts from (B8)
UNSET=(-u GH_HOST -u DEVAGENT_ISSUE_BACKEND_DIR -u DEVAGENT_ROOT -u DEVAGENT_TEST_DEVDOC
       -u DEVAGENT_REPO_ROOT -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_ACTIVE_ISSUE
       -u DEVAGENT_PLUGIN_TEMPLATES)
for _n in $(compgen -e); do
  case "$_n" in DEVAGENT_*_ON_*) UNSET+=(-u "$_n") ;; esac
done

# _run <path> <shim:0|1> — one run of <path>; sets RUN_RC RUN_OUT RUN_US
_run() {
  local p="$1" path="$WORK/ghbin:$PATH" t0 t1 extra=()
  [ "$2" -eq 1 ] && path="$WORK/shim:$path"
  : > "$WORK/count.log"
  : > "$WORK/gh.log"
  case "$p" in trust|trust-devdoc) extra=(DEVAGENT_ISSUE_BACKEND_DIR="$WORK/trustbk") ;; esac
  t0="${EPOCHREALTIME//[.,]/}"
  if [ "$p" = portfolio ]; then
    RUN_OUT="$(env "${UNSET[@]}" DA_HOME="$DA" HOME="$HOMEDIR" PATH="$path" \
        bash "$TREE/scripts/portfolio.sh" --ready 2>&1 < /dev/null)"
  else
    RUN_OUT="$(env "${UNSET[@]}" DA_HOME="$DA" HOME="$HOMEDIR" PATH="$path" BENCH_GH_LOG="$WORK/gh.log" \
        "${extra[@]}" bash "$WORK/drv-$p.sh" "$TREE" 2>&1 < /dev/null)"
  fi
  RUN_RC=$?
  t1="${EPOCHREALTIME//[.,]/}"
  RUN_US=$((t1 - t0))
}

# _verdict <path> — rc 1 (with a message) unless the last run reached its pass
_verdict() {
  local ok=0 edits
  case "$1" in
    trust|trust-devdoc)
      [ "$RUN_RC" -eq 0 ] && [[ "$RUN_OUT" == *TRUST_IN_SCOPE=1* ]] && ok=1 ;;
    transition)
      edits="$(grep -c '^issue edit ' "$WORK/gh.log")"
      [ "$RUN_RC" -eq 0 ] && [[ "$RUN_OUT" == *TRANSITION_OUTCOME=landed* ]] && [ "$edits" -eq 1 ] && ok=1 ;;
    portfolio)
      [ "$RUN_RC" -eq 0 ] && ok=1 ;;
  esac
  [ "$ok" -eq 1 ] && return 0
  echo "config-reads-bench: $1 verdict check failed: rc $RUN_RC" >&2
  printf '%s\n' "$RUN_OUT" | sed 's/^/  | /' >&2
  return 1
}

# _count <path> — "spawns verbs" from the counting run's log
_count() {
  awk -F'\t' -v stop="$([ "$1" = portfolio ] && echo 1 || echo 0)" '
    $1 != "py" { next }
    {
      script = "?"; verb = "-"
      for (i = 2; i <= NF; i++) if ($i ~ /\.py$/) { script = $i; verb = (i < NF ? $(i + 1) : "-"); break }
      if (stop && script ~ /scripts[\/\\]lib[\/\\]portfolio\.py$/) exit
      sub(/.*[\/\\]/, "", script); sub(/\.py$/, "", script)
      v = script ":" verb
      n++; c[v]++; if (!(v in seen)) { seen[v] = 1; o[++k] = v }
    }
    END {
      s = ""; for (i = 1; i <= k; i++) s = s (i > 1 ? "," : "") o[i] ":" c[o[i]]
      printf "%d %s\n", n, (s == "" ? "-" : s)
    }' "$WORK/count.log"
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

printf '# config-reads-bench label=%s tree=%s host=%s bash=%s python3=%s reps=%s date=%s\n' \
  "$LABEL" "$TREE" "$(uname -sr)" "$BASH_VERSION" "$PY_VER" \
  "$([ "$COUNT_ONLY" -eq 1 ] && echo 0 || echo "$REPS")" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"

rc=0
for p in "${PATHS[@]}"; do
  _run "$p" 1
  _verdict "$p" || { rc=1; continue; }
  read -r spawns verbs <<< "$(_count "$p")"
  timing="ms_median=- ms_spread=- ms_min=- ms_max=-"
  if [ "$COUNT_ONLY" -eq 0 ]; then
    t=()
    for ((r = 1; r <= REPS; r++)); do
      _run "$p" 0
      _verdict "$p" || { rc=1; continue 2; }
      t+=("$RUN_US")
    done
    read -r med spr min max <<< "$(_stats "${t[@]}")"
    timing="ms_median=$med ms_spread=$spr ms_min=$min ms_max=$max"
  fi
  printf 'path=%s projects=%s spawns=%s verbs=%s %s\n' "$p" "$NPROJ" "$spawns" "$verbs" "$timing"
done
exit "$rc"
