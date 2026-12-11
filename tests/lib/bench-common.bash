# tests/lib/bench-common.bash — helpers shared by the checked-in benches
# (tests/bench/config-reads.sh, #1046; tests/bench/command-starts.sh, #1199).
# Factored out of config-reads.sh rather than copied (register Issue-565);
# tests/config-reads-bench.bats pins config-reads.sh's output, so it guards
# this file's byte-identity too.
#
# bench_unset_args
#   Sets the array BENCH_UNSET to the `env -u NAME` arguments every bench run
#   starts from (an ambient value would change what a run reads): GH_HOST,
#   DEVAGENT_ISSUE_BACKEND_DIR, DEVAGENT_ROOT, DEVAGENT_TEST_DEVDOC,
#   DEVAGENT_REPO_ROOT, DEVAGENT_ACTIVE_PROJECT, DEVAGENT_ACTIVE_ISSUE,
#   DEVAGENT_PLUGIN_TEMPLATES, and every DEVAGENT_*_ON_* stage override set in
#   the caller. A setter, so call it bare (never inside `$( … )`).
#
# bench_count_py <log> <stop-at-portfolio 0|1>
#   Prints "<spawns> <verbs>" from a python3 spawn log
#   (tests/lib/python3-spawn-log.bash): spawns = its `py` lines; verbs =
#   <script>:<verb>:<count>[,…] in first-seen order, <script> the basename of
#   the first *.py argument minus .py, <verb> the argument after it (`-` when
#   none); `-` for an empty log. With stop=1 the count ends before the first
#   line naming scripts/lib/portfolio.py.
#
# bench_stats <µs…>
#   Prints "<median> <spread> <min> <max>" in ms with one decimal; spread is
#   (max - min) / 2.
#
# bench_fixture_config
#   Prints the generated 14-project, ~900-line config.toml fixture that
#   tests/tools/hook-bench.sh (#1234) and tests/tools/session-bench.sh (#1279)
#   time against when no --config is given. Moved verbatim out of
#   hook-bench.sh: its bytes are part of both benches' "fixture" figures.

bench_unset_args() {
  local _n
  BENCH_UNSET=(-u GH_HOST -u DEVAGENT_ISSUE_BACKEND_DIR -u DEVAGENT_ROOT -u DEVAGENT_TEST_DEVDOC
               -u DEVAGENT_REPO_ROOT -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_ACTIVE_ISSUE
               -u DEVAGENT_PLUGIN_TEMPLATES)
  for _n in $(compgen -e); do
    case "$_n" in DEVAGENT_*_ON_*) BENCH_UNSET+=(-u "$_n") ;; esac
  done
}

bench_count_py() {
  awk -F'\t' -v stop="$2" '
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
    }' "$1"
}

bench_stats() {
  printf '%s\n' "$@" | sort -n | awk '
    { v[NR] = $1 }
    END {
      if (NR % 2) med = v[(NR + 1) / 2]; else med = (v[NR / 2] + v[NR / 2 + 1]) / 2
      printf "%.1f %.1f %.1f %.1f\n", med / 1000, (v[NR] - v[1]) / 2000, v[1] / 1000, v[NR] / 1000
    }'
}

bench_fixture_config() {
  local i j
  printf '[defaults]\nchecklist_template = "standard"\nuse_worktree = true\n\n'
  for i in $(seq 1 14); do
    printf '[project.p%02d]\nsource_dir = "/src/p%02d"\ndevdoc_dir = "/doc/p%02d"\ndefault_baseline = "origin/main"\n' "$i" "$i" "$i"
    for j in $(seq 1 40); do printf 'setting_%02d = "value %02d for project %02d"\n' "$j" "$j" "$i"; done
    printf '\n[project.p%02d.issue_source]\nbackend = "github"\nrepo = "o/p%02d"\ndir_prefix = "Issue-"\n' "$i" "$i"
    printf '\n[project.p%02d.code_source]\nbackend = "github"\nupstream = "o/p%02d"\nfork = "f/p%02d"\n\n' "$i" "$i" "$i"
  done
}
