#!/usr/bin/env bash
# tests/tools/session-bench.sh — time devagent's SessionStart hook
# (hooks/session-rehydrate.sh) in the benchmark states real sessions carry (#1279).
#
# A Linux time is not a Git Bash time: run this on each host and record that host's
# numbers. The first output line names the host and its load.
#
# Usage:
#   session-bench.sh [--root DIR] [--runs N] [--config FILE] [--rounds R] [--count]
#     --root    plugin tree whose hooks/session-rehydrate.sh and scripts/where.sh run
#               (default: this checkout)
#     --runs    single runs per state, 1..999 (default 10)
#     --config  copied into a scratch DA_HOME (default: bench_fixture_config); never
#               edited in place; refused (rc 2) when it already has a [project.bench] table
#     --rounds  four-at-once rounds, 0..999 (default 10; 0 skips them)
#     --count   no timing: one run per state with the python3 spawn log first on PATH
#   An unknown flag, an empty value or an out-of-range number prints usage, rc 2.
#
# Benchmark states (added to the scratch config and DA_HOME; nothing of the caller's
# is read except --config's bytes): [project.bench] with devdoc_dir and source_dir
# under the scratch root and session_rehydrate = true; state/_active.toml names
# bench. Issues are built from DIR/templates/checklist-standard.md: Issue-1 rows 0-8
# [x] (step 9 current); Issue-2 rows 0-3 [x], with questions/01-draft.md an
# unfinished answer (#1244); Issue-3 rows 0-5 [x].
#   working  active_issue = "Issue-1", its issue_dir; [parked] Issue-2, Issue-3
#   idle     active_issue = "", issue_dir = ""; the same [parked]
#   pinned   DEVAGENT_ACTIVE_PROJECT=bench DEVAGENT_ACTIVE_ISSUE=Issue-1; unpinned
#            unsets both
# Every run starts from `env` with bench_unset_args (tests/lib/bench-common.bash) plus
# -u PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT -u DEVAGENT_UNATTENDED (as
# tests/bench/command-starts.sh does), DA_HOME and HOME in the scratch root, cwd the
# bench source_dir, stdin a SessionStart JSON file, and the hook run as an
# executable through its own `#!/usr/bin/env bash` line, as Claude Code runs it.
#
# Verdict, before any timing or counting: in each state the hook's stdout must equal
# its header line, LF, `scripts/where.sh bench`'s stdout (trailing LFs stripped),
# LF, both from DIR and in the same environment. Otherwise it says why on stderr
# and exits 1.
#
# Output: a "# host:" line, then TSV "mode state pin median_ms min_ms max_ms runs",
# rows printed as each completes: single working unpinned, single working pinned,
# single idle unpinned, and (with --rounds > 0) x4 working unpinned, whose runs are
# 4R: each round starts four hooks together in background subshells, each timing
# its own hook run with EPOCHREALTIME. --count replaces the table with
# "count <state> <pin> py=<n> verbs=<script:verb:count,…>" rows (the way #1199
# counts: tests/lib/python3-spawn-log.bash and bench_count_py).
# rc 0 ok; rc 1 a verdict failed; rc 2 usage or environment.

set -u

usage() {
  sed -n '/^# Usage:/,/^#   An unknown flag/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
  echo "usage error: $1" >&2
  exit 2
}
env_die() { echo "session-bench: $*" >&2; exit 2; }

here=${BASH_SOURCE[0]%/*}; [ "$here" = "${BASH_SOURCE[0]}" ] && here=.
root=$(cd "$here/../.." && pwd)
# shellcheck source=../lib/bench-common.bash
. "$here/../lib/bench-common.bash"
# shellcheck source=../lib/python3-spawn-log.bash
. "$here/../lib/python3-spawn-log.bash"
runs=10 rounds=10 config='' count=0

while [ $# -gt 0 ]; do
  case $1 in
    --root|--runs|--config|--rounds)
      [ $# -ge 2 ] && [ -n "$2" ] || usage "$1 needs a non-empty value"
      case $1 in
        --root) root=$2 ;; --runs) runs=$2 ;; --config) config=$2 ;; --rounds) rounds=$2 ;;
      esac
      shift 2 ;;
    --count) count=1; shift ;;
    *) usage "unknown flag: $1" ;;
  esac
done

[[ $runs =~ ^[1-9][0-9]{0,2}$ ]] || usage "--runs must be 1..999"
[[ $rounds =~ ^(0|[1-9][0-9]{0,2})$ ]] || usage "--rounds must be 0..999"
[ -d "$root" ] || usage "--root is not a directory: $root"
root=$(cd "$root" && pwd)
for f in hooks/session-rehydrate.sh scripts/where.sh templates/checklist-standard.md; do
  [ -f "$root/$f" ] || usage "--root has no $f: $root"
done
if [ -n "$config" ]; then
  [ -f "$config" ] && [ -r "$config" ] || usage "--config is not a readable file: $config"
  if grep -Eq '^[[:space:]]*\[[[:space:]]*project\.("bench"|bench)[[:space:]]*[].]' "$config"; then
    usage "--config already has a [project.bench] table: $config"
  fi
fi
[ -n "${EPOCHREALTIME:-}" ] || env_die "needs bash >= 5 for EPOCHREALTIME (this is bash $BASH_VERSION)"

# --- scratch root: the caller's DA_HOME is never read or written -------------------
scratch=$(mktemp -d) || env_die "mktemp failed"
trap 'cd / && rm -rf -- "$scratch"' EXIT
scratch=$(cd "$scratch" && pwd)
da=$scratch/da home=$scratch/home devdoc=$scratch/proj/devdoc src=$scratch/proj/src
mkdir -p "$da/state" "$home" "$devdoc" "$src" || env_die "cannot build the scratch root"

{
  if [ -n "$config" ]; then cat -- "$config"; else bench_fixture_config; fi
  printf '\n[project.bench]\ndevdoc_dir = "%s"\nsource_dir = "%s"\nsession_rehydrate = true\n' \
    "$devdoc" "$src"
} > "$da/config.toml" || env_die "cannot write the scratch config"
printf 'active_project = "bench"\n' > "$da/state/_active.toml"

# mk_issue <id> <last done row 0-8>: the standard checklist, rows 0..<n> [x].
mk_issue() {
  mkdir -p "$devdoc/$1" || return 1
  sed -E -e "s/[{][{]ISSUE_ID[}][}]/$1/" -e 's/[{][{]CREATED_AT[}][}]/2026-12-01T00:00:00+00:00/' \
      -e "s/^- \\[.\\]( +[0-$2]\\.)/- [x]\\1/" \
      "$root/templates/checklist-standard.md" > "$devdoc/$1/checklist.md"
}
if ! { mk_issue Issue-1 8 && mk_issue Issue-2 3 && mk_issue Issue-3 5; }; then env_die "cannot write the bench issues"; fi
grep -q '^- \[ \]  9\. implement$' "$devdoc/Issue-1/checklist.md" \
  || env_die "the bench checklist does not have step 9 (implement) current"
mkdir -p "$devdoc/Issue-2/questions" || env_die "cannot write the bench question"
cat > "$devdoc/Issue-2/questions/01-draft.md" <<'EOF' || env_die "cannot write the bench question"
Kind:        question
Step:        2 draft
Reason:      which reader the draft builds on
Created:     2026-12-01T00:00:00+00:00

## Question

Which reader does the draft build on?

## Options

- a: the shared reader
- b: a new reader

## How to answer

/devagent:answer bench Issue-2 01 a

## Answer

Option:      a
Text:        the shared reader, once its retry is in
EOF

# write_state <working|idle>
write_state() {
  {
    if [ "$1" = working ]; then
      printf 'active_issue = "Issue-1"\nissue_dir = "%s"\n' "$devdoc/Issue-1"
    else
      printf 'active_issue = ""\nissue_dir = ""\n'
    fi
    printf '\n[parked]\n"Issue-2" = true\n"Issue-3" = true\n'
  } > "$da/state/bench.toml" || env_die "cannot write the bench state"
}

session_in=$scratch/session.json
printf '%s\n' '{"session_id":"0f8fad5b-d9cb-469f-a165-70867728950e","transcript_path":"/tmp/t.jsonl","cwd":"/tmp","hook_event_name":"SessionStart","source":"startup"}' \
  > "$session_in"

bench_unset_args
RUN_ENV=(env "${BENCH_UNSET[@]}" -u PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT -u DEVAGENT_UNATTENDED
         DA_HOME="$da" HOME="$home")
hook=$root/hooks/session-rehydrate.sh
HEADER='devAgent — session rehydration (/devagent:catchup for the deep view):'

# set_pin <pinned|unpinned> — PIN, the env assignments of the pin.
set_pin() {
  if [ "$1" = pinned ]; then PIN=(DEVAGENT_ACTIVE_PROJECT=bench DEVAGENT_ACTIVE_ISSUE=Issue-1); else PIN=(); fi
}

cd "$src" || env_die "cannot enter $src"

# verdict <state> <pin> — exit 1 unless the hook prints its header + where.sh's output.
verdict() {
  local want where_rc
  write_state "$1"; set_pin "$2"
  "${RUN_ENV[@]}" "${PIN[@]}" "$hook" < "$session_in" > "$scratch/hook.out" 2>/dev/null
  want=$("${RUN_ENV[@]}" "${PIN[@]}" bash "$root/scripts/where.sh" bench 2>"$scratch/where.err" < /dev/null)
  where_rc=$?
  printf '%s\n%s\n' "$HEADER" "$want" > "$scratch/want.out"
  cmp -s "$scratch/want.out" "$scratch/hook.out" && return 0
  echo "session-bench: verdict failed in state $1 $2: the hook's stdout is not its header + where.sh bench (where.sh rc $where_rc)" >&2
  diff "$scratch/want.out" "$scratch/hook.out" 2>&1 | sed 's/^/  | /' >&2
  sed 's/^/  where.sh stderr: /' "$scratch/where.err" >&2
  exit 1
}

now_us() { local t=${EPOCHREALTIME/[.,]/}; NOW_US=$((10#$t)); }

host="$(uname -srm) bash $BASH_VERSION nproc $(nproc 2>/dev/null || echo ?)"
[ -r /proc/loadavg ] && host="$host load $(cut -d' ' -f1-3 /proc/loadavg)"
printf '# host: %s root %s config %s\n' "$host" "$root" "$([ -n "$config" ] && echo "${config##*/}" || echo fixture)"

STATES=("working unpinned" "working pinned" "idle unpinned")
for sp in "${STATES[@]}"; do verdict "${sp% *}" "${sp#* }"; done

if [ "$count" -eq 1 ]; then
  python3_spawn_log_install "$scratch/shim" "$scratch/count.log" || env_die "cannot install the python3 spawn log"
  for sp in "${STATES[@]}"; do
    write_state "${sp% *}"; set_pin "${sp#* }"
    : > "$scratch/count.log"
    "${RUN_ENV[@]}" PATH="$scratch/shim:$PATH" "${PIN[@]}" "$hook" < "$session_in" > /dev/null 2>&1
    read -r py verbs <<<"$(bench_count_py "$scratch/count.log" 0)"
    printf 'count\t%s\t%s\tpy=%s\tverbs=%s\n' "${sp% *}" "${sp#* }" "$py" "$verbs"
  done
  exit 0
fi

printf 'mode\tstate\tpin\tmedian_ms\tmin_ms\tmax_ms\truns\n'

for sp in "${STATES[@]}"; do
  write_state "${sp% *}"; set_pin "${sp#* }"
  us=()
  for ((r = 0; r < runs; r++)); do
    now_us; s=$NOW_US
    "${RUN_ENV[@]}" "${PIN[@]}" "$hook" < "$session_in" > /dev/null 2>&1
    now_us; us+=($((NOW_US - s)))
  done
  read -r med _ min max <<<"$(bench_stats "${us[@]}")"
  printf 'single\t%s\t%s\t%s\t%s\t%s\t%s\n' "${sp% *}" "${sp#* }" "$med" "$min" "$max" "$runs"
done

if [ "$rounds" -gt 0 ]; then
  write_state working; set_pin unpinned
  us=()
  for ((r = 0; r < rounds; r++)); do
    for k in 1 2 3 4; do
      (
        now_us; s=$NOW_US
        "${RUN_ENV[@]}" "$hook" < "$session_in" > /dev/null 2>&1
        now_us; printf '%s\n' "$((NOW_US - s))" > "$scratch/x4.$k"
      ) &
    done
    wait
    for k in 1 2 3 4; do us+=("$(< "$scratch/x4.$k")"); done
  done
  read -r med _ min max <<<"$(bench_stats "${us[@]}")"
  printf 'x4\tworking\tunpinned\t%s\t%s\t%s\t%s\n' "$med" "$min" "$max" "$((4 * rounds))"
fi
