#!/usr/bin/env bats
# #713 task 7: gates under trust. In scope (TRUST_IN_SCOPE=1, set by
# trust_entry_check), a gate reads the policy alone: config, DA_YES, a tty,
# DEVAGENT_PERMISSION_PUSH_MR and --yes never open a policy-closed gate, and
# nothing prompts. merge_mr and merge_to_all_prs are separate gates.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/file-gate-fixture'

setup() {
  setup_tmp_devagent_home
  cat > "$DA_HOME/config.toml" <<'EOF'
[project.wid.permissions]
push_mr = true
merge_to_all_prs = true
merge_mr = true
commit_devdoc = true
EOF
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/permission.sh"
}

teardown() { teardown_tmp_devagent_home; }

# _in_scope <gate=bool>…: the state trust_entry_check leaves in scope.
_in_scope() {
  local kv
  TRUST_IN_SCOPE=1
  declare -gA TRUST_VAL=([push_mr]=false [merge_to_all_prs]=false [merge_mr]=false [commit_devdoc]=false [file]=false)
  for kv in "$@"; do TRUST_VAL["${kv%%=*}"]="${kv#*=}"; done
}

@test "gates: config push_mr=true does not open a policy-closed gate" {
  type permission_value
  _in_scope
  run permission_value wid push_mr
  [ "$output" = false ]
  run --separate-stderr permission_gate wid push_mr "ship plan"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"permission_gate: push_mr denied (trust policy)"* ]]
  # out of scope the config still decides.
  TRUST_IN_SCOPE=0
  run permission_value wid push_mr
  [ "$output" = true ]
}

@test "gates: DA_YES=1 does not open a policy-closed gate" {
  _in_scope
  DA_YES=1 run --separate-stderr permission_gate wid push_mr "ship plan"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"denied (trust policy)"* ]]
  [[ "$stderr" != *"Proceed with"* ]]
  # positive control: open when the policy says true.
  _in_scope push_mr=true
  # shellcheck disable=SC1007  # DA_YES deliberately empty: no --yes bypass
  DA_YES= run --separate-stderr permission_gate wid push_mr "ship plan"
  [ "$status" -eq 0 ]
}

@test "gates: policy merge_to_all_prs=true leaves merge_mr closed, and the reverse" {
  _in_scope merge_to_all_prs=true
  [ "$(permission_value wid merge_to_all_prs)" = true ]
  [ "$(permission_value wid merge_mr)" = false ]
  _in_scope merge_mr=true
  [ "$(permission_value wid merge_mr)" = true ]
  [ "$(permission_value wid merge_to_all_prs)" = false ]
}

@test "gates: no direct permissions.<gate> config read outside permission.sh" {
  local re='config_get[a-z_]*[^|]*permissions\.(push_mr|commit_devdoc|merge_to_all_prs|merge_mr|file)'
  # positive control: the predicate sees a planted direct read (the shape
  # cleanup.sh:220 had before #713).
  printf '%s\n' 'x="$(config_get_project_field "$project" "permissions.commit_devdoc" 2>/dev/null || echo false)"' \
    > "$BATS_TEST_TMPDIR/planted.sh"
  run grep -nE "$re" "$BATS_TEST_TMPDIR/planted.sh"
  [ "$status" -eq 0 ]
  # every code line elsewhere; doctor's advisory merge_mr/merge_to_all_prs
  # migration hint (never a gate) is the one allow-listed reader.
  run bash -c "grep -rnE '$re' '$PLUGIN_ROOT/scripts' | grep -v '/scripts/lib/permission.sh:' | grep -vE ':[0-9]+:[[:space:]]*#' | grep -vE '/scripts/doctor[.]sh:'"
  [ "$output" = "" ] || { echo "direct gate reads: $output" >&2; false; }
}

# --- capture/file.sh under trust (the policy's `file` gate; backend and repo
# from config, never DEVAGENT_ISSUE_BACKEND / DEVAGENT_REPO_*)

# _file_fixture <file-gate>: project wid (origin acme/widgets) with one capture
# draft, reviewed and stamped, and a policy in scope whose worker is the stub's
# whoami (github:1001).
_file_fixture() {
  trust_fixture_home
  fg_setup
  STUB_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB_BIN"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$STUB_BIN/gh"
  chmod +x "$STUB_BIN/gh"
  export PATH="$STUB_BIN:$PATH"
  export GH_STUB_EVENTS_DIR="$BATS_TEST_TMPDIR/ev" GH_STUB_ARGS_LOG="$BATS_TEST_TMPDIR/args"
  mkdir -p "$GH_STUB_EVENTS_DIR"
  echo '{"login":"worker","id":1001,"type":"User"}' > "$GH_STUB_EVENTS_DIR/user.json"
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/wid"
  SLUG=2026-11-01-x
  mkdir -p "$DEVDOC/Captures/$SLUG"
  printf '# A title\n\nbody\n' > "$DEVDOC/Captures/$SLUG/draft.md"
  fg_stamp "$SLUG" "$DEVDOC"
  cat > "$DA_HOME/config.toml" <<EOF2
[project.wid]
source_dir = "$BATS_TEST_TMPDIR/wid"
devdoc_dir = "$DEVDOC"

[project.wid.permissions]
transition_issue = true
push_mr = true

[project.wid.issue_source]
backend = "github"
repo = "acme/widgets"
dir_prefix = "Issue-"
EOF2
  fg_config
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' \
    'worker_identities = ["github:1001"]' "file = $1"
  export DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_ISSUE_BACKEND_DIR="$PLUGIN_ROOT/scripts/issue"
  export DEVAGENT_ISSUE_BACKEND=gitlab DEVAGENT_REPO_ORIGIN=evil/repo
}

@test "fixture: the leak gate's tracker and names checks pass under this suite's policy (#968)" {
  _file_fixture true
  fg_ready wid github acme/widgets
}

@test "gates: file.sh exits 4 with DEVAGENT_PERMISSION_PUSH_MR=true and policy file=false, and its text has no --yes" {
  _file_fixture false
  export DEVAGENT_PERMISSION_PUSH_MR=true
  run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --slug "$SLUG" --target origin
  [ "$status" -eq 4 ]
  [[ "$stderr" == *"Permission gate: file=false (trust policy)"* ]]
  [[ "$stderr" == *"repo:    acme/widgets"* ]]
  [[ "$stderr" != *"--yes"* ]]
  [ ! -e "$GH_STUB_ARGS_LOG" ]
}

@test "gates: file.sh --yes under trust exits 9" {
  _file_fixture true
  run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --slug "$SLUG" --target origin --yes
  [ "$status" -eq 9 ]
  [[ "$stderr" == *"trust: --yes is refused under a trust policy"* ]]
  [ ! -e "$GH_STUB_ARGS_LOG" ]
}

@test "gates: file.sh under trust files to the config repo through the config backend" {
  _file_fixture true
  run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --slug "$SLUG" --target origin
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  grep -q -- '--repo acme/widgets' "$GH_STUB_ARGS_LOG"
  run grep -c 'evil/repo' "$GH_STUB_ARGS_LOG"
  [ "$output" = 0 ]
}

@test "gates: under a policy every dependency stays text (#1390)" {
  _file_fixture true
  export GH_STUB_ARGV_LOG="$BATS_TEST_TMPDIR/argv" GH_STUB_CREATE_BODY="$BATS_TEST_TMPDIR/body.md"
  local other="$BATS_TEST_TMPDIR/devDoc/other" d n=0
  mkdir -p "$other/Captures/$SLUG"
  printf '%s\n' '' '[project.other]' "source_dir = \"$BATS_TEST_TMPDIR/other\"" "devdoc_dir = \"$other\"" '' \
    '[project.other.issue_source]' 'backend = "github"' 'repo = "other/repo"' 'dir_prefix = "Issue-"' >> "$DA_HOME/config.toml"
  # in scope, then a project the policy does not cover on the same host
  for d in "$DEVDOC" "$other"; do
    n=$((n + 1))
    printf '%s\n' '# A title' '' '## Dependencies' 'Blocked by: #1042' > "$d/Captures/$SLUG/draft.md"
    fg_stamp "$SLUG" "$d"
    rm -f "$GH_STUB_CREATE_BODY"
    DEVAGENT_DEVDOC_DIR="$d" DEVAGENT_PERMISSION_PUSH_MR=true \
      run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --slug "$SLUG" --target origin
    [ "$status" -eq 0 ] || { echo "leg $n: $status $stderr" >&2; false; }
    grep -qxF 'Blocked by (not linked): #1042' "$GH_STUB_CREATE_BODY"
    run grep -c blocked_by "$d/Captures/$SLUG/filed.toml"
    [ "$output" = 0 ]
  done
  [ "$n" -eq 2 ]
  run grep -cE '^\[repo\] \[view\]|--add-blocked-by|graphql' "$GH_STUB_ARGV_LOG"
  [ "$output" = 0 ] || { cat "$GH_STUB_ARGV_LOG" >&2; false; }
}

@test "links-only: a policy on the host exits 9" {
  _file_fixture true
  export GH_STUB_ARGV_LOG="$BATS_TEST_TMPDIR/argv"
  local other="$BATS_TEST_TMPDIR/devDoc/other" d n=0
  mkdir -p "$other/Captures/$SLUG"
  printf '%s\n' '' '[project.other]' "source_dir = \"$BATS_TEST_TMPDIR/other\"" "devdoc_dir = \"$other\"" '' \
    '[project.other.issue_source]' 'backend = "github"' 'repo = "other/repo"' 'dir_prefix = "Issue-"' >> "$DA_HOME/config.toml"
  printf '%s\n' 'issue_num = "7"' 'repo = "acme/widgets"' 'target = "origin"' 'backend = "github"' '' \
    '[blocked_by]' '"1042" = "pending"' > "$BATS_TEST_TMPDIR/filed"
  # in scope, then a project the policy does not cover on the same host
  for d in "$DEVDOC" "$other"; do
    n=$((n + 1))
    cp "$BATS_TEST_TMPDIR/filed" "$d/Captures/$SLUG/filed.toml"
    DEVAGENT_DEVDOC_DIR="$d" DEVAGENT_PERMISSION_PUSH_MR=true \
      run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --links-only --slug "$SLUG" --yes
    [ "$status" -eq 9 ] || { echo "leg $n: $status $stderr" >&2; false; }
    [ -z "$output" ]
    [[ "$stderr" == *"file.sh: trust: links are not written under a trust policy "* ]] || { echo "$stderr" >&2; false; }
    cmp "$BATS_TEST_TMPDIR/filed" "$d/Captures/$SLUG/filed.toml"
  done
  [ "$n" -eq 2 ]
  [ ! -e "$GH_STUB_ARGV_LOG" ] || { cat "$GH_STUB_ARGV_LOG" >&2; false; }
}

# _leak_refused <cause>: the last run held on this cause alone, created nothing,
# and no line offers --yes, which a policy refuses.
_leak_refused() {
  [ "$status" -eq "$(fg_held)" ] || { echo "rc=$status $stderr" >&2; return 1; }
  [[ "$stderr" == *"file.sh: leak-held: capture $SLUG was not filed: $1"$'\n'* ]] || { echo "$stderr" >&2; return 1; }
  [[ "$stderr" != *--yes* ]]
  [ ! -e "$DEVDOC/Captures/$SLUG/.pending" ]
  [ ! -e "$DEVDOC/Captures/$SLUG/filed.toml" ]
  if [ -e "$GH_STUB_ARGS_LOG" ] && grep -q 'issue create' "$GH_STUB_ARGS_LOG"; then echo "an issue was created" >&2; return 1; fi
}

@test "gates: under a policy an unstamped capture is leak-held and no remedy names --yes (#968)" {
  _file_fixture true
  rm "$DEVDOC/Captures/$SLUG/redteam.md"
  run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --slug "$SLUG" --target origin
  _leak_refused review-missing
}

@test "gates: under a policy an unowned tracker is leak-held and no remedy names --yes (#968)" {
  _file_fixture true
  # the owner is not listed, and the stub's account (1001) is not the owner.
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/config.toml" auto_post_owners
  export GH_STUB_GATE_DIR="$BATS_TEST_TMPDIR/gate"
  mkdir -p "$GH_STUB_GATE_DIR"
  echo '{"name":"widgets","owner":{"login":"acme","id":2002}}' > "$GH_STUB_GATE_DIR/repo.json"
  run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --slug "$SLUG" --target origin
  _leak_refused unowned
}

@test "gates: under a policy a custom backend's remedy says a capture cannot be filed there (#968)" {
  _file_fixture true
  # the origin is in scope, so the project is; its fork is on a custom tracker.
  printf '%s\n' '' '[project.wid.issue_source_fork]' 'backend = "acme"' 'repo = "t/x"' >> "$DA_HOME/config.toml"
  # under a policy the backend dir is the plugin's own, so the script goes in a copy of the plugin.
  local copy="$BATS_TEST_TMPDIR/plugin"
  mkdir -p "$copy"
  cp -a "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/.claude-plugin" "$copy/"
  printf '#!/usr/bin/env bash\necho "$1" >> "%s"\necho 7\n' "$BATS_TEST_TMPDIR/acme.log" > "$copy/scripts/issue/acme.sh"
  chmod +x "$copy/scripts/issue/acme.sh"
  run --separate-stderr "$copy/scripts/capture/file.sh" --slug "$SLUG" --target fork
  _leak_refused unowned
  [[ "$stderr" == *$'\n''  unowned: no auto_post_owners entry can list this acme tracker, so a capture cannot be filed there under a trust policy'* ]]
  [ ! -e "$BATS_TEST_TMPDIR/acme.log" ] || ! grep -q create "$BATS_TEST_TMPDIR/acme.log"
}

@test "gates: file.sh under a policy takes the repo from the devdoc's project, never the env" {
  # the #713 review: scope decided from DEVAGENT_DEVDOC_DIR's project while the
  # repo came from DEVAGENT_REPO_ORIGIN let an unscoped devdoc file onto a scoped
  # repo with --yes.
  _file_fixture false
  local other="$BATS_TEST_TMPDIR/devDoc/other"
  mkdir -p "$other/Captures/$SLUG"
  cp "$DEVDOC/Captures/$SLUG/draft.md" "$other/Captures/$SLUG/"
  fg_stamp "$SLUG" "$other"
  cat >> "$DA_HOME/config.toml" <<EOF2

[project.other]
source_dir = "$BATS_TEST_TMPDIR/other"
devdoc_dir = "$other"

[project.other.issue_source]
backend = "github"
repo = "other/repo"
dir_prefix = "Issue-"
EOF2
  export DEVAGENT_DEVDOC_DIR="$other" DEVAGENT_REPO_ORIGIN=acme/widgets DEVAGENT_ISSUE_BACKEND=github
  run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --slug "$SLUG" --target origin --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  grep -q -- '--repo other/repo' "$GH_STUB_ARGS_LOG"
  run grep -c 'acme/widgets' "$GH_STUB_ARGS_LOG"
  [ "$output" = 0 ]
}
