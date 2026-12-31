#!/usr/bin/env bats

load lib/_helpers
bats_require_minimum_version 1.5.0   # run --separate-stderr (#828)

setup() { setup_phase9_env; }
teardown() { teardown_phase9_env; }

@test "depends_add writes a single edge to state file" {
  source "${DEVAGENT_LIB}/depends.sh"
  run depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-101"
  [ "$status" -eq 0 ]

  state_file="${DEVAGENT_STATE_DIR}/${DEVAGENT_TEST_PROJECT}.depends.toml"
  [ -f "${state_file}" ]
  grep -q '\[Issue-100\]' "${state_file}"
  grep -q 'depends_on = \["Issue-101"\]' "${state_file}"
}

@test "depends_add is idempotent for repeated edges" {
  source "${DEVAGENT_LIB}/depends.sh"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-101"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-101"
  count="$(depends_list "${DEVAGENT_TEST_PROJECT}" "Issue-100" | wc -w)"
  [ "${count}" -eq 1 ]
}

@test "depends_add refuses self-dependency" {
  source "${DEVAGENT_LIB}/depends.sh"
  run depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-100"
  [ "$status" -eq 3 ]
}

@test "depends_add appends a second distinct edge" {
  source "${DEVAGENT_LIB}/depends.sh"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-101"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-102"
  deps="$(depends_list "${DEVAGENT_TEST_PROJECT}" "Issue-100")"
  echo "${deps}" | grep -q "Issue-101"
  echo "${deps}" | grep -q "Issue-102"
}

@test "depends_add rejects A->B when B->A already exists" {
  source "${DEVAGENT_LIB}/depends.sh"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-101"
  run depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-101" "Issue-100"
  [ "$status" -eq 4 ]
  echo "$output" | grep -q "cycle"
}

@test "depends_add rejects transitive cycle A->B->C->A" {
  source "${DEVAGENT_LIB}/depends.sh"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-101"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-101" "Issue-102"
  run depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-102" "Issue-100"
  [ "$status" -eq 4 ]
}

@test "depends_graph renders ascii tree" {
  source "${DEVAGENT_LIB}/depends.sh"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-101"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-100" "Issue-102"
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-101" "Issue-102"
  run depends_graph "${DEVAGENT_TEST_PROJECT}"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "Issue-100"
  echo "$output" | grep -q "└── Issue-102"
}

@test "depends_graph on empty project prints '(no dependencies)'" {
  source "${DEVAGENT_LIB}/depends.sh"
  run depends_graph "${DEVAGENT_TEST_PROJECT}"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "no dependencies"
}

# --- ship's preflight (#828): it reads depends_decide, so each test needs backends ---

# _preflight_fixture [<code backend>]: give testproj a code backend (default github) and a
# github tracker, both stubbed, and load the libraries ship.sh has loaded. The stubs answer
# from files in $PF: mr.<n> (mr-state of pull/<n>, exit code in mr.<n>.rc), im.<n> (the
# linked PRs of issue <n>, default none), sc.<n> (its state-class; no file: exit 1). Every
# call is a line of $PF/calls.
_preflight_fixture() {
  local code="${1:-github}" l
  export PF="${TEST_TMP}/stubs"
  mkdir -p "${PF}/code" "${PF}/issue"
  : > "${PF}/calls"
  cat >> "${TEST_TMP}/config.toml" <<EOF

[project.testproj.code_source]
backend = "${code}"

[project.testproj.issue_source]
backend = "github"
repo = "acme/testproj"
EOF
  cat > "${PF}/code/github.sh" <<'EOF'
#!/usr/bin/env bash
echo "code $*" >> "$PF/calls"
v="$1"; shift
case "$v" in
  mr-state)
    n="${1##*/}"
    rc="$(cat "$PF/mr.$n.rc" 2>/dev/null || echo 0)"
    if [ "$rc" != 0 ]; then echo "stub: mr-state failed" >&2; exit "$rc"; fi
    cat "$PF/mr.$n" ;;
  issue-mrs)
    if [ -e "$PF/im.fail" ]; then echo "stub: issue-mrs failed" >&2; exit 1; fi
    shift
    for n in "$@"; do printf 'issue\t%s\t%s\n' "$n" "$(cat "$PF/im.$n" 2>/dev/null || echo none)"; done ;;
  *) exit 2 ;;
esac
EOF
  cp "${PF}/code/github.sh" "${PF}/code/gitlab.sh"
  cat > "${PF}/issue/github.sh" <<'EOF'
#!/usr/bin/env bash
echo "issue $*" >> "$PF/calls"
[ "$1" = state-class ] || exit 2
cat "$PF/sc.$3" 2>/dev/null || { echo "stub: no tracker state for #$3" >&2; exit 1; }
EOF
  chmod +x "${PF}/code/github.sh" "${PF}/code/gitlab.sh" "${PF}/issue/github.sh"
  export DEVAGENT_CODE_BACKEND_DIR="${PF}/code" DEVAGENT_ISSUE_BACKEND_DIR="${PF}/issue"
  # shellcheck source=/dev/null
  for l in depends state transition ci; do source "${DEVAGENT_LIB}/${l}.sh"; done
}

# _pf_deps <dep>...: Issue-100 depends on each, in this order.
_pf_deps() {
  local d out="" sep=""
  for d in "$@"; do out+="${sep}\"${d}\""; sep=", "; done
  printf '[Issue-100]\ndepends_on = [%s]\n' "${out}" > "$(depends_state_file "${DEVAGENT_TEST_PROJECT}")"
}

# _pf_pr <n> <state>: Issue-<n> has a recorded PR, pull/<n>, whose mr-state is <state>.
_pf_pr() {
  state_issue_set_many "${DEVAGENT_TEST_PROJECT}" "Issue-$1" str mr_url "https://github.com/acme/testproj/pull/$1"
  printf '%s\n' "$2" > "${PF}/mr.$1"
}

_preflight() {   # <strict>
  run depends_ship_preflight "${DEVAGENT_TEST_PROJECT}" "Issue-100" "$1"
  echo "status=${status} output=${output}"
  cat "${PF}/calls"
}

@test "depends_ship_preflight: no deps -> exit 0, silent" {
  _preflight_fixture
  _preflight 0
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -s "${PF}/calls" ]
}

@test "depends_ship_preflight: #828 another issue's entry leaves this issue silent" {
  _preflight_fixture
  depends_add "${DEVAGENT_TEST_PROJECT}" "Issue-200" "Issue-101"
  _preflight 1
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -s "${PF}/calls" ]
}

@test "depends_ship_preflight: open dep, non-strict -> warn, exit 0" {
  _preflight_fixture
  _pf_deps Issue-101
  printf 'open\t-\n' > "${PF}/sc.101"
  _preflight 0
  [ "$status" -eq 0 ]
  [ "$output" = "WARNING: Issue-100: unsatisfied dependencies: Issue-101 (open, no PR) (use --strict-deps to block)" ]
  run --separate-stderr depends_ship_preflight "${DEVAGENT_TEST_PROJECT}" Issue-100 0
  [[ "$output" == "WARNING: "* ]]
  [ -z "$stderr" ]
}

@test "depends_ship_preflight: open dep, strict -> block, exit 1" {
  _preflight_fixture
  _pf_deps Issue-101
  printf 'open\t-\n' > "${PF}/sc.101"
  _preflight 1
  [ "$status" -eq 1 ]
  [ "$output" = "depends: blocking ship of Issue-100 — unsatisfied dependencies: Issue-101 (open, no PR)" ]
  run --separate-stderr depends_ship_preflight "${DEVAGENT_TEST_PROJECT}" Issue-100 1
  [ "$status" -eq 1 ]
  [[ "$stderr" == "depends: blocking ship of "* ]]
  [ -z "$output" ]
}

@test "depends_ship_preflight: merged dep -> silent, exit 0" {
  _preflight_fixture
  _pf_deps Issue-101
  _pf_pr 101 MERGED
  _preflight 1
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "${PF}/calls")" = "code mr-state https://github.com/acme/testproj/pull/101" ]
}

@test "depends_ship_preflight: #828 a recorded PR that is open warns" {
  _preflight_fixture
  _pf_deps Issue-101
  _pf_pr 101 OPEN
  _preflight 0
  [ "$status" -eq 0 ]
  [ "$output" = "WARNING: Issue-100: unsatisfied dependencies: Issue-101 (PR open) (use --strict-deps to block)" ]
}

@test "depends_ship_preflight: #828 a merged linked PR satisfies with no recorded PR" {
  _preflight_fixture
  _pf_deps Issue-101
  echo merged > "${PF}/im.101"
  _preflight 1
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "${PF}/calls")" = "code issue-mrs acme/testproj 101" ]
}

@test "depends_ship_preflight: #828 a dependency closed with no PR" {
  _preflight_fixture
  _pf_deps Issue-101
  printf 'done\tcompleted\n' > "${PF}/sc.101"
  _preflight 1
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  grep -qxF "issue state-class acme/testproj 101" "${PF}/calls"

  printf 'not_planned\tnot planned\n' > "${PF}/sc.101"
  _preflight 0
  [ "$status" -eq 0 ]
  [ "$output" = "WARNING: Issue-100: unsatisfied dependencies: Issue-101 (closed: not planned) (use --strict-deps to block)" ]
  _preflight 1
  [ "$status" -eq 1 ]
}

@test "depends_ship_preflight: #828 a failed read is reported as a failed read" {
  _preflight_fixture
  _pf_deps Issue-101
  _pf_pr 101 MERGED
  echo 1 > "${PF}/mr.101.rc"
  _preflight 0
  [ "$status" -eq 0 ]
  [[ "$output" == *"Issue-101 (could not read Issue-101 PR state: stub: mr-state failed)"* ]]
  [[ "$output" != *unmerged* ]]
  _preflight 1
  [ "$status" -eq 1 ]
  [[ "$output" == *"Issue-101 (could not read Issue-101 PR state: stub: mr-state failed)"* ]]
}

@test "depends_ship_preflight: #828 a failed linked-PR read is the reason of each dependency it covered" {
  _preflight_fixture
  _pf_deps Issue-101 Issue-102
  : > "${PF}/im.fail"
  _preflight 0
  [ "$status" -eq 0 ]
  local why="could not read Issue-101, Issue-102 linked PRs: stub: issue-mrs failed"
  [ "$output" = "WARNING: Issue-100: unsatisfied dependencies: Issue-101 (${why}); Issue-102 (${why}) (use --strict-deps to block)" ]
}

@test "depends_ship_preflight: #828 every unsatisfied dependency is named" {
  _preflight_fixture
  _pf_deps Issue-103 Issue-101 Issue-102
  _pf_pr 103 MERGED
  echo 1 > "${PF}/mr.103.rc"
  _pf_pr 101 MERGED
  _pf_pr 102 OPEN
  _preflight 0
  [ "$status" -eq 0 ]
  [ "$output" = "WARNING: Issue-100: unsatisfied dependencies: Issue-103 (could not read Issue-103 PR state: stub: mr-state failed); Issue-102 (PR open) (use --strict-deps to block)" ]
}

@test "depends_ship_preflight: #828 a code backend other than github warns with that reason" {
  _preflight_fixture gitlab
  _pf_deps Issue-101
  _pf_pr 101 MERGED
  _preflight 0
  [ "$status" -eq 0 ]
  [[ "$output" == "WARNING: "*"Issue-101 (dependencies are not decided on the gitlab code backend)"* ]]
  _preflight 1
  [ "$status" -eq 1 ]
  [ ! -s "${PF}/calls" ]
}

# depends_list reads either file as "no dependencies", which must not pass for an answer.
@test "depends_ship_preflight: #828 a dependency file it cannot read never passes" {
  _preflight_fixture
  local file row
  file="$(depends_state_file "${DEVAGENT_TEST_PROJECT}")"
  for row in multi-line directory; do
    echo "row: ${row}"
    rm -rf "${file}"
    if [ "${row}" = directory ]; then mkdir "${file}"
    else printf '[Issue-100]\ndepends_on = [\n  "Issue-101",\n]\n' > "${file}"; fi
    _preflight 0
    [ "$status" -eq 0 ]
    [[ "$output" == "WARNING: Issue-100: cannot read "*" (use --strict-deps to block)" ]]
    _preflight 1
    [ "$status" -eq 1 ]
    [[ "$output" == "depends: blocking ship of Issue-100 — cannot read "* ]]
  done
  [ ! -s "${PF}/calls" ]
}

# The check of the file reads the list, then the preflight, then the decision. Each row
# breaks the read of one of the last two; the check has passed by then.
@test "depends_ship_preflight: #828 a dependency list that is lost between reads never passes" {
  _preflight_fixture
  _pf_deps Issue-101
  _pf_pr 101 MERGED
  eval "_real_$(declare -f depends_list)"
  depends_list() {
    [ "${FUNCNAME[1]}" != "${LOSE_IN}" ] || return 2
    _real_depends_list "$@"
  }
  local LOSE_IN
  for LOSE_IN in depends_ship_preflight depends_decide; do
    echo "row: ${LOSE_IN}"
    _preflight 1
    [ "$status" -eq 1 ]
    [[ "$output" == "depends: blocking ship of Issue-100 — cannot read the dependencies of Issue-100 in "* ]]
  done
  LOSE_IN=none
  _preflight 1    # control: three good reads pass
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# Before bash 5.1 a here-string needs a temp file, so with no writable temp dir every
# `read <<<` fails, the decision's too. A read that always fails stands in for that.
@test "depends_ship_preflight: #828 a here-string that cannot be read never passes (forced state)" {
  _preflight_fixture
  _pf_deps Issue-101
  _pf_pr 101 MERGED
  read() { return 1; }
  run depends_ship_preflight "${DEVAGENT_TEST_PROJECT}" Issue-100 1
  unset -f read
  echo "status=${status} output=${output}"
  [ "$status" -eq 1 ]
  [[ "$output" == "depends: blocking ship of Issue-100 — cannot read the dependencies of Issue-100 in "* ]]
}

# Unreachable while depends_decide keeps its contract, so the decision is replaced.
@test "depends_ship_preflight: #828 a dependency with no status is not satisfied (forced state)" {
  _preflight_fixture
  _pf_deps Issue-101
  # shellcheck disable=SC2034  # read by depends_ship_preflight
  depends_decide() { declare -gA DEPS_STATUS=() DEPS_REASON=(); DEPS_ORDER=(Issue-101) DEPS_STOP="" DEPS_NO_CLASS=""; }
  _preflight 0
  [ "$status" -eq 0 ]
  [ "$output" = "WARNING: Issue-100: unsatisfied dependencies: Issue-101 (undecided) (use --strict-deps to block)" ]
  _preflight 1
  [ "$status" -eq 1 ]
}

# --- #78: fail-loud devdoc resolution (no silent $HOME/devdoc fallback) ---
# Each runs project_devdoc_dir in a fresh `bash -c` with its own hermetic tmp
# DA_HOME so config resolves against that dir's config.toml (overriding the
# suite-wide DA_HOME the helper now sets, #238). DEVAGENT_TEST_DEVDOC is stripped
# for the required/config legs so the real resolution path is exercised.

@test "#78/#246: project_devdoc_dir (resolver moved to config.sh) dies loudly when devdoc_dir cannot be resolved" {
  local tmp_home; tmp_home="$(mktemp -d)"
  printf '[project.otherproj]\ndevdoc_dir = "%s/x"\n' "${tmp_home}" > "${tmp_home}/config.toml"
  run env -u DEVAGENT_TEST_DEVDOC DA_HOME="${tmp_home}" \
    bash -c "source '${DEVAGENT_LIB}/depends.sh'; project_devdoc_dir missingproj"
  rm -rf "${tmp_home}"
  [ "$status" -ne 0 ]
  # match the missing-field leg specifically (distinct from the empty-field leg)
  [[ "$output" == *"cannot resolve devdoc_dir"* ]]
}

@test "#78/#246: project_devdoc_dir (resolver moved to config.sh) dies loudly when devdoc_dir resolves empty" {
  local tmp_home; tmp_home="$(mktemp -d)"
  # field present but empty string: config_get_project_field returns rc 0 + empty,
  # so this exercises the second die leg, not the missing-field leg above.
  printf '[project.emptyproj]\ndevdoc_dir = ""\n' > "${tmp_home}/config.toml"
  run env -u DEVAGENT_TEST_DEVDOC DA_HOME="${tmp_home}" \
    bash -c "source '${DEVAGENT_LIB}/depends.sh'; project_devdoc_dir emptyproj"
  rm -rf "${tmp_home}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"resolved empty"* ]]
}

@test "#78/#246: project_devdoc_dir (resolver moved to config.sh) resolves devdoc_dir from config (self-sourced, no command -v)" {
  local tmp_home; tmp_home="$(mktemp -d)"
  mkdir -p "${tmp_home}/devdoc-target"
  printf '[project.cfgproj]\ndevdoc_dir = "%s/devdoc-target"\n' "${tmp_home}" > "${tmp_home}/config.toml"
  run env -u DEVAGENT_TEST_DEVDOC DA_HOME="${tmp_home}" \
    bash -c "source '${DEVAGENT_LIB}/depends.sh'; project_devdoc_dir cfgproj"
  local expected="${tmp_home}/devdoc-target"
  rm -rf "${tmp_home}"
  [ "$status" -eq 0 ]
  [ "$output" = "${expected}" ]
}

@test "#78/#246: project_devdoc_dir (resolver moved to config.sh) honors DEVAGENT_TEST_DEVDOC override (tolerant leg)" {
  run env DEVAGENT_TEST_DEVDOC=/tmp/devdoc-override-xyz \
    bash -c "source '${DEVAGENT_LIB}/depends.sh'; project_devdoc_dir anyproj"
  [ "$status" -eq 0 ]
  [ "$output" = "/tmp/devdoc-override-xyz" ]
}

# --- #80: DEVAGENT_STATE_DIR defaults in the lib (no caller export needed) ---
# Only ship.sh exported it; the /devagent:depends entry (set -u) hit an unbound
# variable. The lib now defaults it to <devagent_home>/state, honoring DA_HOME.

@test "#80: depends.sh defaults DEVAGENT_STATE_DIR to <devagent_home>/state (honors DA_HOME)" {
  run env -u DEVAGENT_STATE_DIR DA_HOME=/tmp/da80home \
    bash -c "source '${DEVAGENT_LIB}/depends.sh'; printf '%s\n' \"\${DEVAGENT_STATE_DIR:-UNSET}\""
  [ "$status" -eq 0 ]
  [ "$output" = "/tmp/da80home/state" ]
}

@test "#80: depends.sh list works with DEVAGENT_STATE_DIR unset (no unbound error)" {
  local th; th="$(mktemp -d)"
  mkdir -p "${th}/state"
  printf '[Issue-100]\ndepends_on = ["Issue-101"]\n' > "${th}/state/p80.depends.toml"
  run env -u DEVAGENT_STATE_DIR DA_HOME="${th}" DEVAGENT_ACTIVE_PROJECT=p80 \
    bash "${DEVAGENT_REPO_ROOT}/scripts/depends.sh" list
  rm -rf "${th}"
  [ "$status" -eq 0 ]
  [[ "$output" != *"unbound variable"* ]]
  [[ "$output" == *"Issue-100"* ]]
  [[ "$output" == *"Issue-101"* ]]
}

@test "#80: depends_add works with DEVAGENT_STATE_DIR unset (creates default dir)" {
  local th; th="$(mktemp -d)"
  run env -u DEVAGENT_STATE_DIR DA_HOME="${th}" \
    bash -c "source '${DEVAGENT_LIB}/depends.sh'; depends_add p80b Issue-200 Issue-201 && cat \"\$(depends_state_file p80b)\""
  rm -rf "${th}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Issue-201"* ]]
}

@test "#238: the test harness resolves config hermetically, never the operator's real ~/.claude/devagent" {
  # The helper used to export a vestigial DEVAGENT_CONFIG_OVERRIDE (read by no
  # script) and never set DA_HOME, so config_path() fell through to the operator's
  # real ~/.claude/devagent/config.toml. DEVAGENT_TEST_DEVDOC only short-circuits
  # the devdoc_dir lookup, NOT arbitrary config reads. Assert hermeticity on a
  # non-devdoc field. Strip DEVAGENT_TEST_DEVDOC to prove the config path itself
  # (not the short-circuit) is what's isolated.
  source "${DEVAGENT_LIB}/paths.sh"
  source "${DEVAGENT_LIB}/config.sh"
  run env -u DEVAGENT_TEST_DEVDOC bash -c \
    "source '${DEVAGENT_LIB}/paths.sh'; config_path"
  [ "$status" -eq 0 ]
  [ "$output" = "${TEST_TMP}/config.toml" ]
  [ "$output" != "${HOME}/.claude/devagent/config.toml" ]
  # A non-devdoc field reads from the temp config, not the operator's real one.
  run env -u DEVAGENT_TEST_DEVDOC bash -c \
    "source '${DEVAGENT_LIB}/paths.sh'; source '${DEVAGENT_LIB}/config.sh'; config_get_project_field ${DEVAGENT_TEST_PROJECT} source_dir"
  [ "$status" -eq 0 ]
  [ "$output" = "${TEST_TMP}/src" ]
}
