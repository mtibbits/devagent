#!/usr/bin/env bats
# #1046: what the trust entry check, a tracker transition and portfolio.sh read
# from config.toml, pinned as literal expectations. The tests above the Task 5
# marker were committed green on the code BEFORE #1046 batched these reads
# (register Issue-799: guards first, shown red under a one-site mutation), and
# stay unedited after it; later tests are appended below them.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
. "$BATS_TEST_DIRNAME/lib/python3-spawn-log.bash"

setup() {
  setup_tmp_devagent_home
  trust_fixture_home
  unset GH_HOST DEVAGENT_ISSUE_BACKEND_DIR
  P="$BATS_TEST_TMPDIR/p"
  mkdir -p "$P" "$BATS_TEST_TMPDIR/nosys"
  PR="$(cd "$PLUGIN_ROOT" && pwd)"
}

teardown() {
  teardown_tmp_devagent_home
}

# _entry <body…>: write entry.sh — the libraries sourced as an entry point
# sources them, TRUST_SYSTEM_DIRS pointed at an empty dir, then <body> — and
# run it under bash with stderr separate.
_entry() {
  {
    printf '%s\n' 'set -euo pipefail' \
      "source '$PR/scripts/lib/paths.sh'" "source '$PR/scripts/lib/io.sh'" \
      "source '$PR/scripts/lib/config.sh'" "source '$PR/scripts/lib/transition.sh'" \
      "source '$PR/scripts/lib/trust.sh'" "TRUST_SYSTEM_DIRS=('$BATS_TEST_TMPDIR/nosys')"
    printf '%s\n' "$@"
  } > "$BATS_TEST_TMPDIR/entry.sh"
  run --separate-stderr bash "$BATS_TEST_TMPDIR/entry.sh"
}

# _whoami_backend: a backend dir whose github.sh answers whoami with 1001.
_whoami_backend() {
  mkdir -p "$BATS_TEST_TMPDIR/bk"
  printf '%s\n' '#!/usr/bin/env bash' 'case "${1:-}" in whoami) echo 1001 ;; *) exit 2 ;; esac' \
    > "$BATS_TEST_TMPDIR/bk/github.sh"
  chmod +x "$BATS_TEST_TMPDIR/bk/github.sh"
  export DEVAGENT_ISSUE_BACKEND_DIR="$BATS_TEST_TMPDIR/bk"
}

# _policy: the user-level policy scoping github.com/acme/widgets, worker 1001.
_policy() {
  trust_fixture_policy "$HOME/.config/devagent/trust" "${TRUST_FIXTURE_MIN[@]}"
}

# _block <name>: one project of the forbid-roots edge fixture, as TOML.
#   a      tilde devdoc_dir and source_dir, worktree_root unset; in scope
#   b      configured worktree_root
#   c      table-valued devdoc_dir (its read fails: the dir drops out)
#   d      devdoc_dir only (no source_dir: no -wt row)
#   e      worktree_root = "" (the -wt default)
#   xy     a dotted name, never listed
#   empty  an empty name, never listed
#   f<k>   a plain project
_block() {
  case "$1" in
    a) printf '[project.a]\ndevdoc_dir = "~/a-doc"\nsource_dir = "~/s"\n\n'
       printf '[project.a.issue_source]\nbackend = "github"\nrepo = "acme/widgets"\n\n'
       printf '[project.a.permissions]\ntransition_issue = true\n\n' ;;
    b) printf '[project.b]\ndevdoc_dir = "%s/b-doc"\nsource_dir = "%s/b-src"\nworktree_root = "%s/b-wt"\n\n' "$P" "$P" "$P" ;;
    c) printf '[project.c]\nsource_dir = "%s/c-src"\n\n[project.c.devdoc_dir]\nx = 1\n\n' "$P" ;;
    d) printf '[project.d]\ndevdoc_dir = "%s/d-doc"\n\n' "$P" ;;
    e) printf '[project.e]\ndevdoc_dir = "%s/e-doc"\nsource_dir = "%s/e-src"\nworktree_root = ""\n\n' "$P" "$P" ;;
    xy) printf '[project."x.y"]\ndevdoc_dir = "%s/xy-doc"\n\n' "$P" ;;
    empty) printf '[project.""]\ndevdoc_dir = "%s/empty-doc"\n\n' "$P" ;;
    f*) printf '[project.%s]\ndevdoc_dir = "%s/%s-doc"\nsource_dir = "%s/%s-src"\n\n' "$1" "$P" "$1" "$P" "$1" ;;
  esac
}

# _want <name>: the --forbid arguments _block <name> yields, one per line.
_want() {
  local v
  case "$1" in
    a) for v in "$HOME/a-doc" "$HOME/s" "$HOME/s-wt"; do printf -- '--forbid\n%s\n' "$v"; done ;;
    b) for v in "$P/b-doc" "$P/b-src" "$P/b-wt"; do printf -- '--forbid\n%s\n' "$v"; done ;;
    c) for v in "$P/c-src" "$P/c-src-wt"; do printf -- '--forbid\n%s\n' "$v"; done ;;
    d) printf -- '--forbid\n%s\n' "$P/d-doc" ;;
    e) for v in "$P/e-doc" "$P/e-src" "$P/e-src-wt"; do printf -- '--forbid\n%s\n' "$v"; done ;;
    xy|empty) ;;
    f*) for v in "$P/$1-doc" "$P/$1-src" "$P/$1-src-wt"; do printf -- '--forbid\n%s\n' "$v"; done ;;
  esac
}

# _config <name>…: the config holding those blocks, in order.
_config() {
  local n
  for n in "$@"; do _block "$n"; done > "$DA_HOME/config.toml"
}

# _forbid_head: the two roots every list starts with.
_forbid_head() { printf -- '--forbid\n%s\n--forbid\n%s\n' "$DA_HOME" "$PR"; }

@test "equiv: _trust_forbid_roots list on the edge fixture" {
  _config a b c d e xy empty f1
  _entry '_trust_forbid_roots'
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  local want
  want="$(_forbid_head; for n in a b c d e xy empty f1; do _want "$n"; done)"
  [ "$output" = "$want" ] || { diff <(echo "$want") <(echo "$output"); false; }
}

@test "equiv: the loader's --forbid argv for 2 and for 10 projects" {
  _policy
  _whoami_backend
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  local names want got
  for names in "a c" "a b c d e xy empty f1 f2 f3 f4 f5"; do
    # shellcheck disable=SC2086  # word-split on purpose
    _config $names
    : > "$BATS_TEST_TMPDIR/py.log"
    PATH="$BATS_TEST_TMPDIR/shim:$PATH" _entry 'trust_entry_check entry a' 'echo "in_scope=$TRUST_IN_SCOPE"'
    [ "$status" -eq 0 ] || { echo "[$names] rc=$status stderr=$stderr"; false; }
    [ "$output" = "in_scope=1" ] || { echo "[$names] output=$output"; false; }
    got="$(awk -F'\t' '$1 == "py" { for (i = 2; i < NF; i++) if ($i ~ /trust_policy\.py$/ && $(i + 1) == "load") { for (j = i + 3; j <= NF; j++) print $j; exit } }' \
      "$BATS_TEST_TMPDIR/py.log")"
    # shellcheck disable=SC2086
    want="$(_forbid_head; for n in $names; do _want "$n"; done)"
    [ "$got" = "$want" ] || { echo "[$names]"; diff <(echo "$want") <(echo "$got"); false; }
  done
}

@test "equiv: trust_project_for_devdoc answers one, none, several" {
  mkdir -p "$HOME/a-doc" "$P/b-doc" "$P/none-doc"
  {
    printf '[project.a]\ndevdoc_dir = "~/a-doc"\n\n'
    printf '[project.b]\ndevdoc_dir = "%s/b-doc"\n\n' "$P"
    printf '[project.b2]\ndevdoc_dir = "%s/b-doc/."\n\n' "$P"
    printf '[project.c]\nsource_dir = "%s/c-src"\n\n[project.c.devdoc_dir]\nx = 1\n\n' "$P"
  } > "$DA_HOME/config.toml"
  _entry "printf '[%s]\n' \"\$(trust_project_for_devdoc '$HOME/a-doc')\"" \
         "printf '[%s]\n' \"\$(trust_project_for_devdoc '$HOME/a-doc/')\"" \
         "printf '[%s]\n' \"\$(trust_project_for_devdoc '$P/b-doc')\"" \
         "printf '[%s]\n' \"\$(trust_project_for_devdoc '$P/none-doc')\"" \
         "printf '[%s]\n' \"\$(trust_project_for_devdoc '')\""
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = $'[a]\n[a]\n[]\n[]\n[]' ] || { echo "output=$output"; false; }
  # the devdoc entry point resolves the same way under a policy
  _policy
  _whoami_backend
  {
    cat "$DA_HOME/config.toml"
    printf '[project.a.issue_source]\nbackend = "github"\nrepo = "acme/widgets"\n\n'
    printf '[project.a.permissions]\ntransition_issue = true\n'
  } > "$BATS_TEST_TMPDIR/cfg" && mv "$BATS_TEST_TMPDIR/cfg" "$DA_HOME/config.toml"
  _entry "trust_entry_check_devdoc entry '$HOME/a-doc'" 'echo "project=$TRUST_PROJECT in_scope=$TRUST_IN_SCOPE"'
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = "project=a in_scope=1" ] || { echo "output=$output"; false; }
}

# _portfolio_shim: python3 first on PATH that, for scripts/lib/portfolio.py,
# dumps every PORTFOLIO_* name and value (%q, sorted, LC_ALL=C) to $PF_DUMP and
# exits 0; every other call runs the real interpreter.
_portfolio_shim() {
  local real
  real="$(command -v python3)"
  mkdir -p "$BATS_TEST_TMPDIR/pfbin"
  {
    printf '%s\n' '#!/usr/bin/env bash' 'for _a in "$@"; do' \
      '  case "$_a" in */scripts/lib/portfolio.py)' \
      '    for _n in $(compgen -e); do case "$_n" in PORTFOLIO_*) printf "%s=%q\n" "$_n" "${!_n}" ;; esac; done | LC_ALL=C sort > "$PF_DUMP"' \
      '    exit 0 ;;' '  esac' 'done'
    printf 'exec %q "$@"\n' "$real"
  } > "$BATS_TEST_TMPDIR/pfbin/python3"
  chmod +x "$BATS_TEST_TMPDIR/pfbin/python3"
  export PF_DUMP="$BATS_TEST_TMPDIR/pf.dump"
}

# _portfolio_edge: the PORTFOLIO_* edge fixture (projects 0-6), and its dump.
_portfolio_edge() {
  {
    printf '[project.alpha]\ndevdoc_dir = "~/alpha-doc"\nsource_dir = "~/alpha-src"\n\n'
    printf '[project.beta]\ndevdoc_dir = "%s/beta-doc"\nsource_dir = "%s/beta-src"\nworktree_root = ""\nstep_models = "fable"\n\n' "$P" "$P"
    printf '[project.gamma]\ndevdoc_dir = "%s/gamma-doc"\nsource_dir = "%s/gamma-src"\nworktree_root = "%s/gamma-wt"\n\n' "$P" "$P" "$P"
    printf '[project.gamma.step_models]\nthinking = "fable"\ndefault = [{a = 1}]\n\n'
    printf '[project.gamma.step_models.checking]\nx = "y"\n\n'
    printf '[project.delta]\ndevdoc_dir = "%s/delta-doc"\n\n' "$P"
    printf '[project.delta.step_models]\nchecking = "opus"\n\n'
    printf '[project.epsilon]\ndevdoc_dir = "%s/epsilon-doc"\n\n' "$P"
    printf '[project.epsilon.step_models]\nthinking = ""\n\n'
    printf '[project.zeta]\nsource_dir = "%s/zeta-src"\n\n[project.zeta.devdoc_dir]\nx = 1\n\n' "$P"
    printf '[project.eta]\ndevdoc_dir = [{a = 1}]\n'
  } > "$DA_HOME/config.toml"
  printf '[parked]\nIssue-1 = true\nIssue-2 = true\n' > "$DA_HOME/state/alpha.toml"
  printf 'active_issue = "Issue-3"\n' > "$DA_HOME/state/beta.toml"
  printf 'not = toml = [\n' > "$DA_HOME/state/gamma.toml"
  printf 'parked = true\n' > "$DA_HOME/state/delta.toml"
  printf '[parked]\n' > "$DA_HOME/state/zeta.toml"
  {
    printf '%s=%q\n' \
      PORTFOLIO_ACTUALS "$DA_HOME/actuals.json" \
      PORTFOLIO_DEVDOC_0 "$HOME/alpha-doc" PORTFOLIO_DEVDOC_1 "$P/beta-doc" \
      PORTFOLIO_DEVDOC_2 "$P/gamma-doc" PORTFOLIO_DEVDOC_3 "$P/delta-doc" \
      PORTFOLIO_DEVDOC_4 "$P/epsilon-doc" \
      PORTFOLIO_MODEL_CHECKING_2 '<unreadable>' PORTFOLIO_MODEL_CHECKING_3 opus \
      PORTFOLIO_MODEL_DEFAULT_2 '<unreadable>' PORTFOLIO_MODEL_THINKING_2 fable \
      PORTFOLIO_MODEL_THINKING_4 '' \
      PORTFOLIO_NAME_0 alpha PORTFOLIO_NAME_1 beta PORTFOLIO_NAME_2 gamma \
      PORTFOLIO_NAME_3 delta PORTFOLIO_NAME_4 epsilon PORTFOLIO_NAME_5 zeta PORTFOLIO_NAME_6 eta \
      PORTFOLIO_PARKED_0 $'Issue-1\nIssue-2' PORTFOLIO_PARKED_5 '' \
      PORTFOLIO_PROJECT_COUNT 7 \
      PORTFOLIO_SOURCE_0 "$HOME/alpha-src" PORTFOLIO_SOURCE_1 "$P/beta-src" \
      PORTFOLIO_SOURCE_2 "$P/gamma-src" PORTFOLIO_SOURCE_5 "$P/zeta-src" \
      PORTFOLIO_STATE_STATUS_0 read PORTFOLIO_STATE_STATUS_1 read \
      PORTFOLIO_STATE_STATUS_2 unreadable PORTFOLIO_STATE_STATUS_3 unreadable \
      PORTFOLIO_STATE_STATUS_4 absent PORTFOLIO_STATE_STATUS_5 read PORTFOLIO_STATE_STATUS_6 absent \
      PORTFOLIO_WORKTREE_0 "$HOME/alpha-src-wt" PORTFOLIO_WORKTREE_1 "$P/beta-src-wt" \
      PORTFOLIO_WORKTREE_2 "$P/gamma-wt" PORTFOLIO_WORKTREE_5 "$P/zeta-src-wt"
  } | LC_ALL=C sort > "$BATS_TEST_TMPDIR/pf.want"
}

@test "equiv: PORTFOLIO_* dump on the edge fixture" {
  _portfolio_shim
  _portfolio_edge
  PATH="$BATS_TEST_TMPDIR/pfbin:$PATH" run --separate-stderr bash "$PLUGIN_ROOT/scripts/portfolio.sh" --ready
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  diff "$BATS_TEST_TMPDIR/pf.want" "$PF_DUMP"
}

# _gh_stub: gh first on PATH, logging each call's argv (one line) to $GH_LOG.
# The issue carries the labels in $STUB_LABELS (a JSON array of names); every
# label exists on the repo; an edit succeeds.
_gh_stub() {
  mkdir -p "$BATS_TEST_TMPDIR/ghbin"
  # shellcheck disable=SC2016  # the stub's own lines, expanded when it runs
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "$GH_LOG"' \
    'case "${1:-} ${2:-}" in' \
    '  "issue view") jq -cn --argjson l "$STUB_LABELS" "{labels: [\$l[] | {name: .}]}" ;;' \
    '  "label list") s=""; while [ $# -gt 0 ]; do [ "$1" = --search ] && s="${2:-}"; shift; done' \
    '                jq -cn --arg s "$s" "[{name: \$s}]" ;;' \
    '  "issue edit") ;;' '  *) exit 1 ;;' 'esac' > "$BATS_TEST_TMPDIR/ghbin/gh"
  chmod +x "$BATS_TEST_TMPDIR/ghbin/gh"
  export GH_LOG="$BATS_TEST_TMPDIR/gh.log" STUB_LABELS='["in-progress"]'
}

# _w_config <extra TOML…>: project w (issue_source github acme/widgets) plus
# the given lines, which start inside [project.w].
_w_config() {
  {
    printf '[project.w]\ndevdoc_dir = "%s/w-doc"\nsource_dir = "%s/w-src"\n' "$P" "$P"
    printf 'issue_source = { backend = "github", repo = "acme/widgets" }\n'
    printf '%s\n' "$@"
  } > "$DA_HOME/config.toml"
}

_GATE_ON='[project.w.permissions]
transition_issue = true
'
_LABELS='[project.w.github_labels]
on_draft_start = "in-progress"
on_ship = "in-review"
on_merge = "done"
'

# _fire [Issue-7]: route and fire on_ship for project w; output is one line.
_fire() {
  : > "$GH_LOG"
  PATH="$BATS_TEST_TMPDIR/ghbin:$PATH" _entry "transition_route w ${1:-Issue-7}" \
    "transition_fire caller w ${1:-Issue-7} on_ship \"\$TR_BACKEND\" \"\$TR_REPO\" \"\$TR_NUM\"" \
    'printf "outcome=%s rc=%s target=%s\n" "$TRANSITION_OUTCOME" "$TRANSITION_RC" "$TRANSITION_TARGET"'
}

@test "equiv: landed on_ship: outcome, target and gh argv" {
  _gh_stub
  # github_labels mapping
  _w_config "$_GATE_ON" "$_LABELS"
  _fire
  [ "$status" -eq 0 ] && [ "$output" = "outcome=landed rc=0 target=in-review" ] || { echo "1: $output | $stderr"; false; }
  [ "$(cat "$GH_LOG")" = 'issue view 7 --repo acme/widgets --json labels
label list --repo acme/widgets --search in-review --json name --limit 100
issue edit 7 --repo acme/widgets --add-label in-review --remove-label in-progress' ] || { echo "1 gh: $(cat "$GH_LOG")"; false; }
  # issue_workflow-only mapping
  _w_config "$_GATE_ON" '[project.w.issue_workflow]' 'on_ship = "review"' 'on_merge = "closed"'
  _fire
  [ "$status" -eq 0 ] && [ "$output" = "outcome=landed rc=0 target=review" ] || { echo "2: $output | $stderr"; false; }
  [ "$(cat "$GH_LOG")" = 'issue view 7 --repo acme/widgets --json labels
label list --repo acme/widgets --search review --json name --limit 100
issue edit 7 --repo acme/widgets --add-label review' ] || { echo "2 gh: $(cat "$GH_LOG")"; false; }
  # an env override beats the mapping; the other stages still come from config
  _w_config "$_GATE_ON" "$_LABELS"
  DEVAGENT_GITHUB_LABEL_ON_SHIP=hot _fire
  [ "$status" -eq 0 ] && [ "$output" = "outcome=landed rc=0 target=hot" ] || { echo "3: $output | $stderr"; false; }
  [ "$(cat "$GH_LOG")" = 'issue view 7 --repo acme/widgets --json labels
label list --repo acme/widgets --search hot --json name --limit 100
issue edit 7 --repo acme/widgets --add-label hot --remove-label in-progress' ] || { echo "3 gh: $(cat "$GH_LOG")"; false; }
  # unmapped
  _w_config "$_GATE_ON"
  _fire
  [ "$status" -eq 0 ] && [ "$output" = "outcome=unmapped rc=0 target=" ] || { echo "4: $output | $stderr"; false; }
  [ ! -s "$GH_LOG" ]
  # gated
  _w_config '[project.w.permissions]' 'transition_issue = false' "$_LABELS"
  _fire
  [ "$status" -eq 0 ] && [ "$output" = "outcome=gated rc=0 target=" ] || { echo "5: $output | $stderr"; false; }
  [ ! -s "$GH_LOG" ]
  # fork_only
  _w_config 'fork_only = true' "$_GATE_ON" "$_LABELS"
  _fire
  [ "$status" -eq 0 ] && [ "$output" = "outcome=fork-only rc=0 target=" ] || { echo "6: $output | $stderr"; false; }
  [ ! -s "$GH_LOG" ]
  # an unparseable config: the gate reads `|| true`, so it is gated
  printf '[project.w\nbroken\n' > "$DA_HOME/config.toml"
  _fire
  [ "$status" -eq 0 ] && [ "$output" = "outcome=gated rc=0 target=" ] || { echo "7: $output | $stderr"; false; }
  [ ! -s "$GH_LOG" ]
}

# _refusal <token-text>: exit 9 and that first stderr line.
_refusal() {
  [ "$status" -eq 9 ] || { echo "rc=$status output=$output stderr=$stderr"; return 1; }
  local first="${stderr%%$'\n'*}"
  [ "$first" = "entry.sh: trust: $1 — host-level refusal (exit 9): stop and fix the host; do not retry or work around it" ] \
    || { echo "stderr: $stderr"; return 1; }
}

@test "equiv: trust refusals" {
  _policy
  _whoami_backend
  # transition-off
  _w_config '[project.w.permissions]' 'transition_issue = false'
  _entry 'trust_entry_check entry w'
  _refusal 'permissions.transition_issue is not true for project w; trust needs the quarantine and claim writes'
  # disk-backend
  {
    printf '[project.w]\ndevdoc_dir = "%s/w-doc"\n\n' "$P"
    printf '[project.w.issue_source]\nbackend = "disk"\nrepo = "%s/issues"\n' "$P"
  } > "$DA_HOME/config.toml"
  _entry 'trust_entry_check entry w'
  _refusal 'disk issue backend is not supported under a trust policy'
  # local-backend
  _w_config "$_GATE_ON" '[project.w.code_source]' 'backend = "local"'
  _entry 'trust_entry_check entry w'
  _refusal 'local code backend is not supported under a trust policy'
  # scope-unkeyable
  {
    printf '[project.w]\ndevdoc_dir = "%s/w-doc"\n\n' "$P"
    printf '[project.w.issue_source]\nbackend = "github"\nrepo = "not-a-repo"\n\n%s' "$_GATE_ON"
  } > "$DA_HOME/config.toml"
  _entry 'trust_entry_check entry w'
  _refusal 'the github source not-a-repo of project w cannot be keyed against the policy (not a github repo)'
  # scope-unresolved: no project, and a devdoc dir two projects share
  _w_config "$_GATE_ON" '[project.w2]' "devdoc_dir = \"$P/w-doc\""
  mkdir -p "$P/w-doc"
  _entry 'trust_entry_check entry ""'
  _refusal 'entry could not resolve a project, so its trust scope is unknown'
  _entry "trust_entry_check_devdoc entry '$P/w-doc'"
  _refusal 'entry could not resolve a project, so its trust scope is unknown'
}

# ---- Task 5 marker: tests below were added after the guards above ----------

@test "key-each: each record equals key for that triple" {
  local triples=(
    github acme/widgets ""
    github acme/widgets github.com
    github acme/widgets ghe.corp
    github github.com/acme/widgets ghe.corp
    github https://github.com/Acme/Widgets.git ""
    github git@github.com:acme/widgets.git ""
    gitlab group/sub/proj ""
    gitlab group/proj https://gl.corp/api/v4
    jira ABC https://corp.atlassian.net
    jira ABC ""
    github not-a-repo ""
    custom acme/widgets ""
  )
  run --separate-stderr trust_py key-each "${triples[@]}"
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "${#lines[@]}" -eq 12 ] || { echo "$output"; false; }
  local i rc out
  for ((i = 0; i < ${#triples[@]}; i += 3)); do
    rc=0
    if [ -n "${triples[i + 2]}" ]; then
      out="$(trust_py key "${triples[i]}" "${triples[i + 1]}" --host "${triples[i + 2]}" 2>/dev/null)" || rc=$?
    else
      out="$(trust_py key "${triples[i]}" "${triples[i + 1]}" 2>/dev/null)" || rc=$?
    fi
    if [ "$rc" -eq 0 ]; then
      [ "${lines[i / 3]}" = $'0\t'"$out" ] || { echo "triple $((i / 3)): ${lines[i / 3]} vs key $out"; false; }
    else
      [ "$rc" -eq 2 ] && [ "${lines[i / 3]}" = $'2\t' ] || { echo "triple $((i / 3)): rc=$rc ${lines[i / 3]}"; false; }
    fi
  done
  # the bad repo, the hostless jira key and the custom backend are the 2 records
  [ "$(printf '%s\n' "$output" | grep -c $'^2\t$')" -eq 3 ]
  run --separate-stderr trust_py key-each github acme/widgets
  [ "$status" -eq 2 ] && [ -z "$output" ]
  run --separate-stderr trust_py key-each
  [ "$status" -eq 2 ] && [ -z "$output" ]
}

# _verdict_of <python3-dir|""> : run trust_entry_check entry a on the edge
# fixture with the spawn log (behind <python3-dir> when given); prints the
# loader argv, then rc, scope keys and whoami.
_verdict_of() {
  : > "$BATS_TEST_TMPDIR/py.log"
  PATH="${1:+$1:}$BATS_TEST_TMPDIR/shim:$PATH" _entry 'rc=0; trust_entry_check entry a || rc=$?' \
    'echo "rc=$rc in=$TRUST_IN_SCOPE keys=${TRUST_SCOPE_KEYS[*]} whoami=$TRUST_WHOAMI"'
  awk -F'\t' '$1 == "py" { for (i = 2; i < NF; i++) if ($i ~ /trust_policy\.py$/ && $(i + 1) == "load") { for (j = i + 3; j <= NF; j++) print $j; exit } }' \
    "$BATS_TEST_TMPDIR/py.log"
  printf 'status=%s %s\n' "$status" "$output"
}

# _py_wrap <dir> <case-body>: <dir>/python3 runs <case-body> on the verb
# after the first *.py argument ($v), then execs the python3 behind it on PATH.
_py_wrap() {
  local dir="$1" body="$2"
  mkdir -p "$dir"
  {
    printf '%s\n' '#!/usr/bin/env bash' 'v=""; p=0' \
      'for a in "$@"; do if [ "$p" = 1 ]; then v="$a"; break; fi; case "$a" in *.py) p=1 ;; esac; done' \
      "next=\"\$(PATH=\"\${PATH#*$dir:}\" command -v python3)\""
    printf '%s\n' "$body"
    printf '%s\n' 'exec "$next" "$@"'
  } > "$dir/python3"
  chmod +x "$dir/python3"
}

@test "equiv: batch verbs failing give the same verdict" {
  _policy
  _whoami_backend
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  _config a b c d e xy empty f1 f2
  local primed failed
  primed="$(_verdict_of "")"
  # primed: both batches ran and the memo answered every read
  grep -q $'trust_policy.py\tkey-each' "$BATS_TEST_TMPDIR/py.log" \
    && ! grep -qE $'\t(get|list-tables)\t' "$BATS_TEST_TMPDIR/py.log" \
    && ! grep -q $'trust_policy.py\tkey\t' "$BATS_TEST_TMPDIR/py.log" || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
  _py_wrap "$BATS_TEST_TMPDIR/fail" 'case "$v" in get-each|key-each) exit 3 ;; esac'
  failed="$(_verdict_of "$BATS_TEST_TMPDIR/fail")"
  [ "$failed" = "$primed" ] || { diff <(echo "$primed") <(echo "$failed"); false; }
  [[ "$primed" == *"status=0 rc=0 in=1 keys=github:github.com/acme/widgets whoami=github:1001" ]] || { echo "$primed"; false; }
  # the failed run read per key: list-tables, gets and a key per host
  grep -q $'\tlist-tables\t' "$BATS_TEST_TMPDIR/py.log" && grep -q $'trust_policy.py\tkey\t' "$BATS_TEST_TMPDIR/py.log" \
    || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
}

@test "trust: a CR or misframed key-each record voids the key memo; the verdict equals the unprimed run" {
  _policy
  _whoami_backend
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  _config a c f1
  # two triples, so a CR sits inside the output: Git Bash's $( ) drops a
  # trailing CRLF as a line end
  printf '[project.a.issue_source_fork]\nbackend = "github"\nrepo = "mtibbits/widgets"\n' >> "$DA_HOME/config.toml"
  local want got shape
  _py_wrap "$BATS_TEST_TMPDIR/nokeys" 'case "$v" in key-each) exit 3 ;; esac'
  want="$(_verdict_of "$BATS_TEST_TMPDIR/nokeys")"
  [[ "$want" == *"status=0 rc=0 in=1 keys=github:github.com/acme/widgets whoami=github:1001" ]] || { echo "$want"; false; }
  # well-framed, the memo answers every key: one key-each, no key
  got="$(_verdict_of "")"
  [ "$got" = "$want" ] || { diff <(echo "$want") <(echo "$got"); false; }
  [ "$(grep -c $'trust_policy.py\tkey-each\t' "$BATS_TEST_TMPDIR/py.log")" -eq 1 ] \
    && ! grep -q $'trust_policy.py\tkey\t' "$BATS_TEST_TMPDIR/py.log" || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
  for shape in cr extra short tab; do
    case "$shape" in
      cr)    _py_wrap "$BATS_TEST_TMPDIR/$shape" 'case "$v" in key-each) "$next" "$@" | sed "s/\$/\r/"; exit 0 ;; esac' ;;
      extra) _py_wrap "$BATS_TEST_TMPDIR/$shape" 'case "$v" in key-each) "$next" "$@"; printf "0\tgithub:x/y\n"; exit 0 ;; esac' ;;
      short) _py_wrap "$BATS_TEST_TMPDIR/$shape" 'case "$v" in key-each) exit 0 ;; esac' ;;
      tab)   _py_wrap "$BATS_TEST_TMPDIR/$shape" 'case "$v" in key-each) "$next" "$@" | sed "s/^0\t/0\t\t/"; exit 0 ;; esac' ;;
    esac
    got="$(_verdict_of "$BATS_TEST_TMPDIR/$shape")"
    [ "$got" = "$want" ] || { echo "[$shape]"; diff <(echo "$want") <(echo "$got"); false; }
    # the memo was voided: the keys were formed one start each
    grep -q $'trust_policy.py\tkey\t' "$BATS_TEST_TMPDIR/py.log" || { echo "[$shape]"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
  done
}

@test "trust: no memo survives trust_entry_check" {
  _policy
  _whoami_backend
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  _config a c f1
  : > "$BATS_TEST_TMPDIR/py.log"
  PATH="$BATS_TEST_TMPDIR/shim:$PATH" _entry 'trust_entry_check entry a' \
    'n0="$(grep -c "^py" "'"$BATS_TEST_TMPDIR"'/py.log")"' \
    'config_get_project_field a source_dir >/dev/null; config_list_projects >/dev/null' \
    'n1="$(grep -c "^py" "'"$BATS_TEST_TMPDIR"'/py.log")"' \
    'echo "during=$n0 later=$((n1 - n0)) $(compgen -v | grep -cE "^(_CONFIG_PRIME|_TRUST_KEY)")"'
  [ "$status" -eq 0 ] && [ "$output" = "during=3 later=2 0" ] || { echo "rc=$status out=$output err=$stderr"; false; }
}

@test "equiv: trust_entry_check_devdoc primed: one hit, several, none" {
  _policy
  _whoami_backend
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  mkdir -p "$HOME/a-doc" "$P/d-doc" "$P/none-doc"
  {
    _block a; _block d
    printf '[project.d2]\ndevdoc_dir = "%s/d-doc/."\n\n' "$P"
  } > "$DA_HOME/config.toml"
  PATH="$BATS_TEST_TMPDIR/shim:$PATH" _entry "trust_entry_check_devdoc entry '$HOME/a-doc/'" 'echo "project=$TRUST_PROJECT in=$TRUST_IN_SCOPE"'
  [ "$status" -eq 0 ] && [ "$output" = "project=a in=1" ] || { echo "rc=$status out=$output err=$stderr"; false; }
  [ "$(grep -c '^py' "$BATS_TEST_TMPDIR/py.log")" -eq 4 ] || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
  _entry "trust_entry_check_devdoc entry '$P/d-doc'"
  _refusal 'entry could not resolve a project, so its trust scope is unknown'
  _entry "trust_entry_check_devdoc entry '$P/none-doc'"
  _refusal 'entry could not resolve a project, so its trust scope is unknown'
}

# ---- Task 6 (transition) ----------------------------------------------------

# _smf <backend> <project> <stage> [VAR=value…]: the project fields
# stage_map_target reads (from the spawn log), then `---`, then what
# stage_map_fields prints; both one per line.
_smf() {
  local b="$1" p="$2" s="$3"
  shift 3
  : > "$BATS_TEST_TMPDIR/py.log"
  run env "$@" PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "source '$PR/scripts/lib/paths.sh'; source '$PR/scripts/lib/io.sh'
    source '$PR/scripts/lib/config.sh'; source '$PR/scripts/lib/transition.sh'
    stage_map_target '$b' '$p' '$s' >/dev/null 2>&1 || true
    awk -F'\t' -v p='project.$p.' '\$1 == \"py\" && \$3 == \"get\" { k = \$5; if (index(k, p) == 1) k = substr(k, length(p) + 1); print k }' '$BATS_TEST_TMPDIR/py.log'
    echo ---
    stage_map_fields '$b' '$p' '$s'"
}

@test "stage_map_fields: equals the keys stage_map_target reads" {
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  printf '[project.w]\nissue_workflow = { on_ship = "review", on_merge = "done" }\n' > "$DA_HOME/config.toml"
  _smf github w on_ship
  [ "$output" = $'github_labels.on_ship\nissue_workflow.on_ship\n---\ngithub_labels.on_ship\nissue_workflow.on_ship' ] || { echo "$output"; false; }
  _smf gitlab w on_merge
  [ "$output" = $'gitlab_labels.on_merge\nissue_workflow.on_merge\n---\ngitlab_labels.on_merge\nissue_workflow.on_merge' ] || { echo "$output"; false; }
  local b
  for b in jira disk custom; do
    _smf "$b" w on_ship
    [ "$output" = $'issue_workflow.on_ship\n---\nissue_workflow.on_ship' ] || { echo "[$b] $output"; false; }
  done
  # nothing read, nothing listed: an env override, no project, a stage that is
  # not on_*, no config file
  _smf github w on_ship DEVAGENT_GITHUB_LABEL_ON_SHIP=x
  [ "$output" = "---" ] || { echo "override: $output"; false; }
  _smf github "" on_ship
  [ "$output" = "---" ] || { echo "no project: $output"; false; }
  _smf github w quarantine
  [ "$output" = "---" ] || { echo "quarantine: $output"; false; }
  rm "$DA_HOME/config.toml"
  _smf github w on_ship
  [ "$output" = "---" ] || { echo "no config: $output"; false; }
}

@test "equiv: get-many failing gives the same outcome, target and gh argv" {
  _gh_stub
  _py_wrap "$BATS_TEST_TMPDIR/fail" 'case "$v" in get-many) exit 3 ;; esac'
  local cfg primed failed n=0
  local -a cfgs=(
    "$_GATE_ON$_LABELS"
    "${_GATE_ON}[project.w.issue_workflow]
on_ship = \"review\""
    "fork_only = true
$_GATE_ON$_LABELS"
    "[project.w.permissions]
transition_issue = false
$_LABELS"
  )
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  for cfg in "${cfgs[@]}"; do
    n=$((n + 1))
    _w_config "$cfg"
    : > "$BATS_TEST_TMPDIR/py.log"
    PATH="$BATS_TEST_TMPDIR/shim:$PATH" _fire
    primed="$status $output $(cat "$GH_LOG")"
    # primed: the batch ran and no key was read on its own
    grep -q $'\tget-many\t' "$BATS_TEST_TMPDIR/py.log" && ! grep -q $'\tget\t' "$BATS_TEST_TMPDIR/py.log" \
      || { echo "[$n] primed"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
    : > "$BATS_TEST_TMPDIR/py.log"
    PATH="$BATS_TEST_TMPDIR/fail:$BATS_TEST_TMPDIR/shim:$PATH" _fire
    failed="$status $output $(cat "$GH_LOG")"
    [ "$failed" = "$primed" ] || { echo "[$n]"; diff <(echo "$primed") <(echo "$failed"); false; }
    grep -q $'\tget\t' "$BATS_TEST_TMPDIR/py.log" || { echo "[$n] failed"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
  done
  [[ "$primed" == "0 outcome=gated rc=0 target="* ]] || { echo "$primed"; false; }
}

# ---- Task 7 (portfolio) -----------------------------------------------------

# _pf_run [python3-dir]: portfolio.sh --ready through the spawn log (behind
# <python3-dir> when given), which runs the dump shim; the log and the dump
# are reset first.
_pf_run() {
  : > "$BATS_TEST_TMPDIR/py.log"; rm -f "$PF_DUMP"
  PATH="${1:+$1:}$BATS_TEST_TMPDIR/shim:$PATH" run --separate-stderr bash "$PLUGIN_ROOT/scripts/portfolio.sh" --ready
}

# _pf_shims: the dump shim, then the spawn log in front of it.
_pf_shims() {
  _portfolio_shim
  PATH="$BATS_TEST_TMPDIR/pfbin:$PATH" python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
}

@test "equiv: batch verbs failing give the same PORTFOLIO_* dump" {
  _pf_shims
  _portfolio_edge
  _pf_run
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  cp "$PF_DUMP" "$BATS_TEST_TMPDIR/primed.dump"
  # primed: both batches ran and the memo answered every read
  grep -q $'\tget-each\t' "$BATS_TEST_TMPDIR/py.log" && grep -q $'\tlist-keys-many\t' "$BATS_TEST_TMPDIR/py.log" \
    && ! grep -qE $'\t(get|list-keys|list-tables)\t' "$BATS_TEST_TMPDIR/py.log" \
    || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
  _py_wrap "$BATS_TEST_TMPDIR/fail" 'case "$v" in get-each|list-keys-many) exit 3 ;; esac'
  _pf_run "$BATS_TEST_TMPDIR/fail"
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  cmp "$BATS_TEST_TMPDIR/primed.dump" "$PF_DUMP" || { diff "$BATS_TEST_TMPDIR/primed.dump" "$PF_DUMP"; false; }
  cmp "$BATS_TEST_TMPDIR/pf.want" "$PF_DUMP"
  grep -q $'\tlist-keys\t' "$BATS_TEST_TMPDIR/py.log" || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
}

@test "portfolio: a table-valued devdoc_dir under the prime prints no _toml stderr line; PORTFOLIO_* equal the unprimed run" {
  _pf_shims
  printf '[project.z]\nsource_dir = "%s/z-src"\n\n[project.z.devdoc_dir]\nx = 1\n' "$P" > "$DA_HOME/config.toml"
  _py_wrap "$BATS_TEST_TMPDIR/fail" 'case "$v" in get-each|list-keys-many) exit 3 ;; esac'
  _pf_run "$BATS_TEST_TMPDIR/fail"
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  cp "$PF_DUMP" "$BATS_TEST_TMPDIR/unprimed.dump"
  # the unprimed read says so on stderr (B5: the line the prime drops)
  [[ "$stderr" == *"_toml: 'project.z.devdoc_dir' is a table, not a value"* ]] || { echo "stderr=$stderr"; false; }
  _pf_run
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  [ -z "$stderr" ] || { echo "stderr=$stderr"; false; }
  cmp "$BATS_TEST_TMPDIR/unprimed.dump" "$PF_DUMP"
  grep -qx 'PORTFOLIO_SOURCE_0=.*/z-src' "$PF_DUMP" && ! grep -q '^PORTFOLIO_DEVDOC_0=' "$PF_DUMP"
}

@test "trust: a US in a repo or host never joins two key triples in the key memo" {
  # final review #1: origin a/b keyed on GH_HOST "s<US>github.com" and fork
  # "a/b<US>s" keyed on github.com join to the same <b> US <r> US <h>; each
  # lookup must still print what `key` prints for its own triple.
  _policy
  {
    printf '[project.w]\ndevdoc_dir = "%s/w-doc"\n' "$P"
    printf 'issue_source = { backend = "github", repo = "a/b" }\n'
    printf 'issue_source_fork = { backend = "github", repo = "a/b\\u001Fs" }\n'
  } > "$DA_HOME/config.toml"
  _entry 'trust_locate_host; trust_load' \
    'config_prime_each issue_source.backend issue_source.repo issue_source_fork.backend issue_source_fork.repo' \
    "GH_HOST=\$'s\\x1fgithub.com'" '_trust_keys_prime w' \
    'for t in "a/b|github.com" "a/b|$GH_HOST" "a/b"$'"'"'\x1f'"'"'"s|github.com" "a/b"$'"'"'\x1f'"'"'"s|$GH_HOST"; do' \
    '  r="${t%%|*}" h="${t#*|}"' \
    '  m="$(_trust_key_one github "$r" "$h")"; k="$(_trust_py key github "$r" --host "$h")"' \
    '  [ "$m" = "$k" ] && echo same || printf "DIFF memo=%q key=%q\n" "$m" "$k"' \
    'done'
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = $'same\nsame\nsame\nsame' ] || { echo "$output"; false; }
}

# _src_verdict <tag> <python3-dir|"">: _verdict_of for the current config and
# policy into $BATS_TEST_TMPDIR/<tag>.v, then its stderr without the failed
# batch's own warning line (`… failed (rc N); reading per key`).
_src_verdict() {
  _verdict_of "$2" > "$BATS_TEST_TMPDIR/$1.v"
  printf '%s' "$stderr" | grep -v 'reading per key$' >> "$BATS_TEST_TMPDIR/$1.v" || true
}

@test "equiv: gitlab, jira and non-built-in sources: the primed verdict equals the failed-batch one" {
  # redmr #1046: _trust_keys_prime predicts the keys trust_project_scope asks
  # for; on these sources too every key comes from the memo, and the verdict
  # (loader argv, rc, scope, stderr) equals the per-key run's.
  _whoami_backend
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  _py_wrap "$BATS_TEST_TMPDIR/fail" 'case "$v" in get-each|key-each) exit 3 ;; esac'
  local gl='trackers = { gitlab = { api_url = "https://gl.corp/api/v4" } }'
  local jr='trackers = { jira = { base_url = "https://corp.atlassian.net" } }'
  local gl_key c b r tr extra want ke n=0
  gl_key="$(trust_py key gitlab group/proj --host https://gl.corp/api/v4)"
  # <backend>|<repo>|<policy trackers line>|<scopes, when not the github one>|<status>|<key-each starts>
  # (a label approval takes one scope, so the in-scope gitlab case has its own)
  local -a cases=(
    "gitlab|group/proj|||0|1"
    "gitlab|group/proj|$gl||0|1"
    "gitlab|group/proj|$gl|\"$gl_key\"|in|1"
    "jira|ABC|||0|0"
    "jira|ABC|$jr||0|1"
    "mygh|acme/widgets|||9|1"
    "custom|someone/else|||0|1"
  )
  for c in "${cases[@]}"; do
    n=$((n + 1))
    IFS='|' read -r b r tr extra want ke <<< "$c"
    trust_fixture_policy "$HOME/.config/devagent/trust" "scopes = [${extra:-\"github:github.com/acme/widgets\"}]" \
      'worker_identities = ["github:1001"]' ${tr:+"$tr"}
    {
      printf '[project.a]\ndevdoc_dir = "%s/a-doc"\nsource_dir = "%s/a-src"\n' "$P" "$P"
      printf 'issue_source = { backend = "%s", repo = "%s" }\n' "$b" "$r"
      printf 'permissions = { transition_issue = true }\n\n'
      _block f1
    } > "$DA_HOME/config.toml"
    _src_verdict primed ""
    # primed: one key-each (none when no key can be formed), never a per-key key
    [ "$(grep -c $'trust_policy.py\tkey-each\t' "$BATS_TEST_TMPDIR/py.log")" -eq "$ke" ] \
      && ! grep -q $'trust_policy.py\tkey\t' "$BATS_TEST_TMPDIR/py.log" \
      || { echo "[$n $b] primed"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
    _src_verdict failed "$BATS_TEST_TMPDIR/fail"
    cmp -s "$BATS_TEST_TMPDIR/primed.v" "$BATS_TEST_TMPDIR/failed.v" \
      || { echo "[$n $b]"; diff "$BATS_TEST_TMPDIR/primed.v" "$BATS_TEST_TMPDIR/failed.v"; false; }
    # the failed run formed its keys one start each
    [ "$ke" -eq 0 ] || grep -q $'trust_policy.py\tkey\t' "$BATS_TEST_TMPDIR/py.log" \
      || { echo "[$n $b] failed"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
    case "$want" in
      0)  grep -qx 'status=0 rc=0 in=0 keys= whoami=' "$BATS_TEST_TMPDIR/primed.v" ;;
      # in scope: whoami runs only then, and the fixture has no gitlab backend
      in) grep -qx 'status=9 ' "$BATS_TEST_TMPDIR/primed.v" && grep -q 'whoami failed for group/proj' "$BATS_TEST_TMPDIR/primed.v" ;;
      9)  grep -qx 'status=9 ' "$BATS_TEST_TMPDIR/primed.v" && grep -q 'cannot be keyed' "$BATS_TEST_TMPDIR/primed.v" ;;
    esac || { echo "[$n $b] want $want"; cat "$BATS_TEST_TMPDIR/primed.v"; false; }
  done
}
