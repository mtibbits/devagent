#!/usr/bin/env bats
# bats file_tags=gitbash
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

@test "trust count: a prime that stores nothing adds its one failed start to the per-key reads" {
  # redmr #1046: with get-each failing, _trust_keys_prime starts nothing, so
  # the run is the per-key reads the check made before #1046, plus the one
  # failed batch: list-tables 1; 14 gets (3 path fields x 2 projects for the
  # forbid roots, the disk check's 2, the scope's 4, the code backend, the
  # gate); load 1; key 1. 17 + 1 = 18.
  local T="$BATS_TEST_TMPDIR" lib="$REPO/scripts/lib" real
  export DA_HOME="$T/da" HOME="$T/home"
  mkdir -p "$DA_HOME" "$HOME/.config/devagent/trust" "$T/nosys" "$T/bk" "$T/fail"
  printf '%s\n' 'approval = { kind = "label", id = "LA_ready" }' 'screen_model = "off"' \
    'scopes = ["github:github.com/acme/widgets"]' 'worker_identities = ["github:1001"]' \
    > "$HOME/.config/devagent/trust/policy.toml"
  {
    printf '[project.w]\ndevdoc_dir = "%s/p/w-doc"\nsource_dir = "%s/p/w-src"\n' "$T" "$T"
    printf 'issue_source = { backend = "github", repo = "acme/widgets" }\n'
    printf 'permissions = { transition_issue = true }\n\n'
    printf '[project.v]\ndevdoc_dir = "%s/p/v-doc"\nsource_dir = "%s/p/v-src"\n' "$T" "$T"
  } > "$DA_HOME/config.toml"
  printf '%s\n' '#!/usr/bin/env bash' 'case "${1:-}" in whoami) echo 1001 ;; *) exit 2 ;; esac' > "$T/bk/github.sh"
  chmod +x "$T/bk/github.sh"
  # the spawn log execs this wrapper, which fails get-each and runs the rest
  real="$(command -v python3)"
  printf '%s\n' '#!/usr/bin/env bash' 'v=""; p=0' \
    'for a in "$@"; do if [ "$p" = 1 ]; then v="$a"; break; fi; case "$a" in *.py) p=1 ;; esac; done' \
    '[ "$v" != get-each ] || exit 3' "exec '$real' \"\$@\"" > "$T/fail/python3"
  chmod +x "$T/fail/python3"
  . "$REPO/tests/lib/python3-spawn-log.bash"
  PATH="$T/fail:$PATH" python3_spawn_log_install "$T/shim" "$T/py.log"
  run env DEVAGENT_ISSUE_BACKEND_DIR="$T/bk" PATH="$T/shim:$PATH" bash -c "set -euo pipefail
    exec 2>'$T/stderr'
    source '$lib/paths.sh'; source '$lib/io.sh'; source '$lib/config.sh'; source '$lib/transition.sh'; source '$lib/trust.sh'
    TRUST_SYSTEM_DIRS=('$T/nosys')
    trust_entry_check entry w
    echo \"in=\$TRUST_IN_SCOPE keys=\${TRUST_SCOPE_KEYS[*]} whoami=\$TRUST_WHOAMI\""
  [ "$status" -eq 0 ] && [ "$output" = "in=1 keys=github:github.com/acme/widgets whoami=github:1001" ] \
    || { echo "rc=$status out=$output"; cat "$T/stderr"; false; }
  # the failed batch warns once; nothing else reaches stderr
  [ "$(wc -l < "$T/stderr")" -eq 1 ] && grep -q 'config_prime_each: get-each failed (rc 3); reading per key$' "$T/stderr" \
    || { cat "$T/stderr"; false; }
  [ "$(_verbs "$T/py.log")" = "_toml:get-each:1,_toml:list-tables:1,_toml:get:14,trust_policy:load:1,trust_policy:key:1" ] \
    || { echo "verbs: $(_verbs "$T/py.log")"; cat "$T/py.log"; false; }
}

# _tr_count <config-lines…>: project w (issue_source github acme/widgets; the
# issue carries in-progress) with those lines inside [project.w], routed and
# fired on_ship through the real github.sh and a gh stub, with the spawn log.
# Prints `outcome=<o> edits=<n> spawns=<n> verbs=<list>`. Env overrides pass
# through the caller's environment.
_tr_count() {
  local T="$BATS_TEST_TMPDIR" lib="$REPO/scripts/lib" out
  export DA_HOME="$T/da" HOME="$T/home"
  mkdir -p "$DA_HOME" "$HOME" "$T/ghbin"
  {
    printf '[project.w]\ndevdoc_dir = "%s/p/w-doc"\nsource_dir = "%s/p/w-src"\n' "$T" "$T"
    printf 'issue_source = { backend = "github", repo = "acme/widgets" }\n'
    printf '%s\n' "$@"
  } > "$DA_HOME/config.toml"
  # shellcheck disable=SC2016  # the stub's own lines, expanded when it runs
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "$GH_LOG"' 'case "${1:-} ${2:-}" in' \
    '  "issue view") echo "{\"labels\":[{\"name\":\"in-progress\"}]}" ;;' \
    '  "label list") s=""; while [ $# -gt 0 ]; do [ "$1" = --search ] && s="${2:-}"; shift; done; printf "[{\"name\":\"%s\"}]\n" "$s" ;;' \
    '  "issue edit") ;;' '  *) exit 1 ;;' 'esac' > "$T/ghbin/gh"
  chmod +x "$T/ghbin/gh"
  . "$REPO/tests/lib/python3-spawn-log.bash"
  [ -x "$T/shim/python3" ] || python3_spawn_log_install "$T/shim" "$T/py.log"
  : > "$T/py.log"; : > "$T/gh.log"
  out="$(env -u DEVAGENT_ISSUE_BACKEND_DIR GH_LOG="$T/gh.log" PATH="$T/shim:$T/ghbin:$PATH" bash -c "set -euo pipefail
    source '$lib/paths.sh'; source '$lib/io.sh'; source '$lib/config.sh'; source '$lib/transition.sh'
    transition_route w Issue-7
    transition_fire caller w Issue-7 on_ship \"\$TR_BACKEND\" \"\$TR_REPO\" \"\$TR_NUM\"
    echo \"\$TRANSITION_OUTCOME\"" 2>/dev/null)"
  printf 'outcome=%s edits=%s spawns=%s verbs=%s\n' "$out" "$(grep -c '^issue edit ' "$T/gh.log")" \
    "$(grep -c '^py' "$T/py.log")" "$(_verbs "$T/py.log")"
}

@test "transition count: landed on_ship, github_labels mapping" {
  _pin transition 2 'spawns=3 verbs=_toml:get-many:3'
  _pin transition 10 'spawns=3 verbs=_toml:get-many:3'
}

@test "transition count: issue_workflow-only mapping" {
  run _tr_count 'permissions = { transition_issue = true }' 'issue_workflow = { on_draft_start = "in-progress", on_ship = "review", on_merge = "closed" }'
  [ "$output" = "outcome=landed edits=1 spawns=3 verbs=_toml:get-many:3" ] || { echo "$output"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
}

@test "transition count: gated is 2; three env overrides is 2" {
  run _tr_count 'permissions = { transition_issue = false }' 'github_labels = { on_ship = "in-review" }'
  [ "$output" = "outcome=gated edits=0 spawns=2 verbs=_toml:get-many:2" ] || { echo "$output"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
  export DEVAGENT_GITHUB_LABEL_ON_DRAFT_START=a DEVAGENT_GITHUB_LABEL_ON_SHIP=b DEVAGENT_GITHUB_LABEL_ON_MERGE=c
  run _tr_count 'permissions = { transition_issue = true }'
  [ "$output" = "outcome=landed edits=1 spawns=2 verbs=_toml:get-many:2" ] || { echo "$output"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
}

@test "transition: unparseable config is gated on the primed path" {
  run _tr_count 'permissions = { transition_issue = true' 'broken'
  # one failed batch per prime, then today's per-key reads: route 1 + 2, fire 1 + 1 (the gate)
  [ "$output" = "outcome=gated edits=0 spawns=5 verbs=_toml:get-many:2,_toml:get:3" ] || { echo "$output"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
}

@test "portfolio count: 2 and 10 projects" {
  _pin portfolio 2 'spawns=3 verbs=_toml:validate:1,_toml:get-each:1,_toml:list-keys-many:1'
  _pin portfolio 10 'spawns=3 verbs=_toml:validate:1,_toml:get-each:1,_toml:list-keys-many:1'
}

@test "portfolio: 60 projects still make 3 starts" {
  _pin portfolio 60 'spawns=3 verbs=_toml:validate:1,_toml:get-each:1,_toml:list-keys-many:1'
}
