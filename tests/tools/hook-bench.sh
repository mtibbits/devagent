#!/usr/bin/env bash
# tests/tools/hook-bench.sh — time devagent's four guard hooks against a bare-bash
# floor measured in the same run (#1234).
#
# A Linux time times a factor is not a Git Bash time: run this on each host and
# record that host's numbers. The first output line names the host and its load.
#
# Usage:
#   hook-bench.sh [--root DIR] [--runs N] [--config FILE] [--pin NAME | --unpinned]
#                 [--cases off,on,stale,large-off,large-on]
#     --root      plugin tree whose hooks/ are timed (default: this checkout); pass a
#                 worktree at the base sha to time "today"
#     --runs      positive integer <= 999 (default 10); medians are reported
#     --config    copied into a scratch DA_HOME (default: a generated 14-project,
#                 ~900-line fixture); never edited in place
#     --pin       DEVAGENT_ACTIVE_PROJECT for the timed calls (default: bench)
#     --unpinned  time with no env pin; the scratch pointer names --pin instead
#   An unknown flag, an empty value, or a bad --runs/--cases prints usage, rc 2.
#
# Cases (the four guard keys are written into [defaults] and [project.<pin>] of the
# scratch config, replacing any existing value):
#   off        every guard off, fresh stamps, a small PreToolUse Bash input (ls -la)
#   on         every guard on, fresh stamps, the same non-matching input
#   stale      as off, with the stamp files deleted before every call (the directory stays)
#   large-off  as off, with 100 KB inputs (Write for active-pointer-guard, Bash for
#              git-guard and commit-guard, PostToolUse for preship-dirty-tree)
#   large-on   as on, with the 100 KB inputs
#
# Output: a "# host:" line, then TSV "case hook median_ms floor_ms ratio runs", one
# row per hook per case, printed as each row completes. Hooks and the floor run as
# executables through their own `#!/usr/bin/env bash` line, as Claude Code runs them.

set -u

usage() {
  sed -n '/^# Usage:/,/^#   An unknown flag/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
  echo "usage error: $1" >&2
  exit 2
}

here=${BASH_SOURCE[0]%/*}; [ "$here" = "${BASH_SOURCE[0]}" ] && here=.
root=$(cd "$here/../.." && pwd)
runs=10 config='' pin=bench unpinned=0 cases=off,on,stale,large-off,large-on

while [ $# -gt 0 ]; do
  case $1 in
    --root|--runs|--config|--pin|--cases)
      [ $# -ge 2 ] && [ -n "$2" ] || usage "$1 needs a non-empty value"
      case $1 in
        --root) root=$2 ;; --runs) runs=$2 ;; --config) config=$2 ;;
        --pin) pin=$2 ;; --cases) cases=$2 ;;
      esac
      shift 2 ;;
    --unpinned) unpinned=1; shift ;;
    *) usage "unknown flag: $1" ;;
  esac
done

[[ $runs =~ ^[1-9][0-9]{0,2}$ ]] || usage "--runs must be a positive integer <= 999"
[[ $pin =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || usage "--pin must match ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}\$"
IFS=, read -r -a case_list <<<"$cases"
[ "${#case_list[@]}" -gt 0 ] || usage "--cases is empty"
for c in "${case_list[@]}"; do
  case $c in off|on|stale|large-off|large-on) ;; *) usage "unknown case: $c" ;; esac
done
HOOKS=(git-guard active-pointer-guard commit-guard preship-dirty-tree)
for h in "${HOOKS[@]}"; do
  [ -f "$root/hooks/$h.sh" ] || usage "--root has no hooks/$h.sh: $root"
done
[ -z "$config" ] || [ -r "$config" ] || usage "--config is not readable: $config"

# --- scratch home: the caller's DA_HOME is never read or written ------------------
scratch=$(mktemp -d) || exit 1
trap 'rm -rf -- "$scratch"' EXIT
export DA_HOME="$scratch/da"
mkdir -p "$DA_HOME/state" "$scratch/in"
unset DEVAGENT_TEST_HOOK_STAMP_SEAM DEVAGENT_GIT_GUARD_OVERRIDE DEVAGENT_ACTIVE_POINTER_GUARD_OVERRIDE \
  DEVAGENT_COMMIT_GUARD_OVERRIDE DEVAGENT_PRESHIP_DIRTY_TREE_OVERRIDE
if [ "$unpinned" -eq 1 ]; then unset DEVAGENT_ACTIVE_PROJECT; else export DEVAGENT_ACTIVE_PROJECT="$pin"; fi
printf 'active_project = "%s"\n' "$pin" > "$DA_HOME/state/_active.toml"

base_cfg="$scratch/base.toml"
if [ -n "$config" ]; then
  cp -- "$config" "$base_cfg"
else
  {
    printf '[defaults]\nchecklist_template = "standard"\nuse_worktree = true\n\n'
    for i in $(seq 1 14); do
      printf '[project.p%02d]\nsource_dir = "/src/p%02d"\ndevdoc_dir = "/doc/p%02d"\ndefault_baseline = "origin/main"\n' "$i" "$i" "$i"
      for j in $(seq 1 40); do printf 'setting_%02d = "value %02d for project %02d"\n' "$j" "$j" "$i"; done
      printf '\n[project.p%02d.issue_source]\nbackend = "github"\nrepo = "o/p%02d"\ndir_prefix = "Issue-"\n' "$i" "$i"
      printf '\n[project.p%02d.code_source]\nbackend = "github"\nupstream = "o/p%02d"\nfork = "f/p%02d"\n\n' "$i" "$i" "$i"
    done
  } > "$base_cfg"
fi

# write_cfg <true|false> — the four keys in [defaults] and [project.<pin>].
write_cfg() {
  python3 - "$base_cfg" "$DA_HOME/config.toml" "$pin" "$1" <<'PY'
import re, sys
src, dst, pin, val = sys.argv[1:5]
keys = ("git_guard", "active_pointer_guard", "commit_guard", "preship_dirty_tree")
drop = re.compile(r"^\s*(%s)\s*=" % "|".join(keys))
lines = [l for l in open(src, encoding="utf-8").read().splitlines() if not drop.match(l)]
block = ["%s = %s" % (k, val) for k in keys]
def insert_after(header):
    for i, l in enumerate(lines):
        if l.strip() == header:
            lines[i + 1:i + 1] = block
            return True
    return False
if not insert_after("[defaults]"):
    lines[0:0] = ["[defaults]"] + block + [""]
if not insert_after("[project.%s]" % pin):
    lines.extend(["", "[project.%s]" % pin] + block)
open(dst, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
  backdate
}
backdate() {
  local n; printf -v n '%(%s)T' -1
  touch -d "@$((n - 120))" -- "$DA_HOME/config.toml" "$DA_HOME/state/_active.toml"
}

# --- inputs ----------------------------------------------------------------------
big=$(head -c 102400 /dev/zero | tr '\0' a)
common='"session_id":"0f8fad5b-d9cb-469f-a165-70867728950e","transcript_path":"/tmp/t.jsonl","cwd":"/tmp"'
printf '{%s,"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls -la","description":"List files"}}' \
  "$common" > "$scratch/in/small-pre"
printf '{%s,"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls -la","description":"List files"},"tool_response":{"stdout":"total 0","stderr":"","interrupted":false}}' \
  "$common" > "$scratch/in/small-post"
printf '{%s,"hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"/tmp/x.txt","content":"%s"}}' \
  "$common" "$big" > "$scratch/in/large-write"
printf '{%s,"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls -la","description":"%s"}}' \
  "$common" "$big" > "$scratch/in/large-pre"
printf '{%s,"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls -la","description":"List files"},"tool_response":{"stdout":"%s","stderr":"","interrupted":false}}' \
  "$common" "$big" > "$scratch/in/large-post"

input_for() {   # input_for <case> <hook>
  case $1 in
    large-*)
      case $2 in
        active-pointer-guard) echo "$scratch/in/large-write" ;;
        preship-dirty-tree)   echo "$scratch/in/large-post" ;;
        *)                    echo "$scratch/in/large-pre" ;;
      esac ;;
    *) [ "$2" = preship-dirty-tree ] && echo "$scratch/in/small-post" || echo "$scratch/in/small-pre" ;;
  esac
}

floor="$scratch/floor.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$floor"; chmod +x "$floor"

# --- timing ----------------------------------------------------------------------
now_us() { local t=${EPOCHREALTIME/[.,]/}; NOW_US=$((10#$t)); }

# time_one <exe> <input> <stale:0|1> — leaves the µs in T_US.
time_one() {
  local s
  # stale: the stamp files go, the directory stays (a real stale call never pays the
  # first-ever mkdir).
  [ "$3" -eq 1 ] && rm -f -- "$DA_HOME/state/hook-stamps/"*
  now_us; s=$NOW_US
  "$1" < "$2" >/dev/null 2>&1
  now_us; T_US=$((NOW_US - s))
}

median_ms() {   # median of the µs arguments, in ms with 2 decimals
  printf '%s\n' "$@" | sort -n | awk '{a[NR]=$1} END {m = (NR % 2) ? a[(NR+1)/2] : (a[NR/2] + a[NR/2+1]) / 2; printf "%.2f", m / 1000}'
}

host="$(uname -srm) bash $BASH_VERSION nproc $(nproc 2>/dev/null || echo ?)"
[ -r /proc/loadavg ] && host="$host load $(cut -d' ' -f1-3 /proc/loadavg)"
printf '# host: %s root %s pin %s%s\n' "$host" "$root" "$pin" "$([ "$unpinned" -eq 1 ] && echo ' (unpinned)')"
printf 'case\thook\tmedian_ms\tfloor_ms\tratio\truns\n'

for c in "${case_list[@]}"; do
  case $c in on|large-on) write_cfg true ;; *) write_cfg false ;; esac
  stale=0; [ "$c" = stale ] && stale=1
  rm -rf -- "$DA_HOME/state/hook-stamps"
  for h in "${HOOKS[@]}"; do
    exe="$root/hooks/$h.sh"; in=$(input_for "$c" "$h")
    time_one "$exe" "$in" 0                     # warm-up: primes the stamp
    hook_us=() floor_us=()
    for ((r = 0; r < runs; r++)); do
      time_one "$floor" "$in" 0; floor_us+=("$T_US")
      time_one "$exe" "$in" "$stale"; hook_us+=("$T_US")
    done
    hm=$(median_ms "${hook_us[@]}"); fm=$(median_ms "${floor_us[@]}")
    ratio=$(awk -v h="$hm" -v f="$fm" 'BEGIN { printf "%.2f", (f > 0) ? h / f : 0 }')
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$c" "$h" "$hm" "$fm" "$ratio" "$runs"
  done
done
