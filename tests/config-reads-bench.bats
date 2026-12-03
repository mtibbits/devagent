#!/usr/bin/env bats
# #1046: the python3 starts of the in-scope trust entry check, one landed
# GitHub transition and portfolio.sh before portfolio.py, pinned by driving the
# checked-in benchmark (tests/bench/config-reads.sh) in --count-only mode, so
# its argument parsing, fixture and verdict checks stay runnable. The counts do
# not depend on the number of configured projects, so each is pinned at two
# values of N. Wall time is reported by the bench, never gated here.

load 'helpers/common'

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
BENCH="$REPO/tests/bench/config-reads.sh"

setup() { devagent_test_setup; }
teardown() { devagent_test_teardown; }

@test "bench: usage errors exit 2" {
  run bash "$BENCH" --no-such-flag
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"unknown argument '--no-such-flag'"* ]]
  run bash "$BENCH" --reps 3
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"--reps must be at least 5"* ]]
  run bash "$BENCH" --path nowhere --count-only
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"unknown --path 'nowhere'"* ]]
  run bash "$BENCH" --projects 0 --count-only
  [ "$status" -eq 2 ] || { echo "$output"; false; }
}

@test "bench: --count-only prints one well-formed line per path" {
  run bash "$BENCH" --count-only --projects 2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local re='^path=(trust|trust-devdoc|transition|portfolio) projects=2 spawns=[0-9]+ verbs=[a-z_?-]+:[a-z-]+:[0-9]+(,[a-z_?-]+:[a-z-]+:[0-9]+)* ms_median=- ms_spread=- ms_min=- ms_max=-$'
  [[ "${lines[0]}" == "# config-reads-bench label="*" reps=0 date="* ]] || { echo "$output"; false; }
  [ "${#lines[@]}" -eq 5 ] || { echo "$output"; false; }
  local i want=(trust trust-devdoc transition portfolio)
  for i in 1 2 3 4; do
    [[ "${lines[$i]}" =~ $re ]] || { echo "line $i: ${lines[$i]}"; false; }
    [[ "${lines[$i]}" == "path=${want[$((i - 1))]} "* ]] || { echo "line $i: ${lines[$i]}"; false; }
  done
}

# _pin <path> <N> <counts>: the bench's --count-only line for <path> at <N>
# projects is exactly `path=<path> projects=<N> <counts> ms_*=-`.
_pin() {
  run bash "$BENCH" --count-only --path "$1" --projects "$2"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "${lines[1]}" = "path=$1 projects=$2 $3 ms_median=- ms_spread=- ms_min=- ms_max=-" ] \
    || { echo "want: path=$1 projects=$2 $3"; echo "got:  ${lines[1]}"; return 1; }
}

# _verbs <log>: a spawn log's <script>:<verb>:<count> list, as the bench prints it.
_verbs() {
  awk -F'\t' '$1 == "py" {
      s = "?"; v = "-"
      for (i = 2; i <= NF; i++) if ($i ~ /\.py$/) { s = $i; v = (i < NF ? $(i + 1) : "-"); break }
      sub(/.*[\/\\]/, "", s); sub(/\.py$/, "", s); k = s ":" v
      c[k]++; if (!(k in seen)) { seen[k] = 1; o[++n] = k }
    }
    END { for (i = 1; i <= n; i++) printf "%s%s:%d", (i > 1 ? "," : ""), o[i], c[o[i]] }' "$1"
}

@test "trust count: in-scope trust_entry_check, 2 and 10 projects" {
  _pin trust 2 'spawns=3 verbs=_toml:get-each:1,trust_policy:load:1,trust_policy:key-each:1'
  _pin trust 10 'spawns=3 verbs=_toml:get-each:1,trust_policy:load:1,trust_policy:key-each:1'
}

@test "trust count: trust_entry_check_devdoc, 2 and 10 projects" {
  _pin trust-devdoc 2 'spawns=4 verbs=_toml:get-each:2,trust_policy:load:1,trust_policy:key-each:1'
  _pin trust-devdoc 10 'spawns=4 verbs=_toml:get-each:2,trust_policy:load:1,trust_policy:key-each:1'
}

@test "trust count: fork source, GH_HOST set, trackers.github.host set" {
  # B4: the in-scope issue_source is host-qualified (a bare in-scope repo with
  # GH_HOST set refuses gh-host-bare); the bare issue_source_fork is out of
  # scope, so its keys are formed on github.com, GH_HOST and the tracker host.
  local T="$BATS_TEST_TMPDIR" lib="$REPO/scripts/lib"
  export DA_HOME="$T/da" HOME="$T/home"
  mkdir -p "$DA_HOME" "$HOME/.config/devagent/trust" "$T/nosys" "$T/bk"
  printf '%s\n' 'approval = { kind = "label", id = "LA_ready" }' 'screen_model = "off"' \
    'scopes = ["github:github.com/acme/widgets"]' 'worker_identities = ["github:1001"]' \
    'trackers = { github = { host = "ghe.example.com" } }' > "$HOME/.config/devagent/trust/policy.toml"
  {
    printf '[project.w]\ndevdoc_dir = "%s/p/w-doc"\nsource_dir = "%s/p/w-src"\n' "$T" "$T"
    printf 'issue_source = { backend = "github", repo = "github.com/acme/widgets" }\n'
    printf 'issue_source_fork = { backend = "github", repo = "mtibbits/widgets" }\n'
    printf 'permissions = { transition_issue = true }\n\n'
    printf '[project.v]\ndevdoc_dir = "%s/p/v-doc"\nsource_dir = "%s/p/v-src"\n' "$T" "$T"
  } > "$DA_HOME/config.toml"
  printf '%s\n' '#!/usr/bin/env bash' 'case "${1:-}" in whoami) echo 1001 ;; *) exit 2 ;; esac' > "$T/bk/github.sh"
  chmod +x "$T/bk/github.sh"
  . "$REPO/tests/lib/python3-spawn-log.bash"
  python3_spawn_log_install "$T/shim" "$T/py.log"
  run env GH_HOST=github.com DEVAGENT_ISSUE_BACKEND_DIR="$T/bk" PATH="$T/shim:$PATH" bash -c "set -euo pipefail
    source '$lib/paths.sh'; source '$lib/io.sh'; source '$lib/config.sh'; source '$lib/transition.sh'; source '$lib/trust.sh'
    TRUST_SYSTEM_DIRS=('$T/nosys')
    trust_entry_check entry w
    echo \"in=\$TRUST_IN_SCOPE keys=\${TRUST_SCOPE_KEYS[*]} whoami=\$TRUST_WHOAMI\""
  [ "$status" -eq 0 ] && [ "$output" = "in=1 keys=github:github.com/acme/widgets whoami=github:1001" ] \
    || { echo "rc=$status out=$output"; false; }
  [ "$(_verbs "$T/py.log")" = "_toml:get-each:1,trust_policy:load:1,trust_policy:key-each:1" ] \
    || { echo "verbs: $(_verbs "$T/py.log")"; cat "$T/py.log"; false; }
}
