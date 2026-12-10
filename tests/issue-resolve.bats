#!/usr/bin/env bats
# bats file_tags=gitbash
# #1098 Task 4: scripts/issue-resolve.sh <project> <token> [--origin|--fork],
# the model's door to the resolver (spec §6.1): it prints the full id a leading
# token names, or exits issue-not-token (16) when the token starts the note.
# Codes are read through trust_exit_code, never written here as literals.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'

setup() {
  setup_tmp_devagent_home
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  unset DEVAGENT_UNATTENDED DEVAGENT_TEST_DEVDOC DEVAGENT_ACTIVE_ISSUE DEVAGENT_ACTIVE_PROJECT DEVAGENT_PROJECT
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/wid"
  mkdir -p "$DEVDOC" "$BATS_TEST_TMPDIR/wid"
  _cfg origin
  S="$PLUGIN_ROOT/scripts/issue-resolve.sh"
}

teardown() { teardown_tmp_devagent_home; }

_cfg() {
  {
    printf '[project.wid]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$BATS_TEST_TMPDIR/wid" "$DEVDOC"
    printf '\n[project.wid.issue_source]\nbackend = "github"\nrepo = "acme/widgets"\ndir_prefix = "Issue-"\n'
    [ "$1" != both ] || printf '\n[project.wid.issue_source_fork]\nbackend = "github"\nrepo = "me/widgets"\ndir_prefix = "Issue-Fork-"\n'
  } > "$DA_HOME/config.toml"
}

_code() { bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; trust_exit_code "$1"' _ "$1"; }

# _tree: one hash over the state dir and the devdoc tree (names and bytes).
_tree() { (cd "$BATS_TEST_TMPDIR" && find "$DA_HOME/state" devDoc -type f -o -type d | LC_ALL=C sort | while read -r p; do printf '%s ' "$p"; [ -f "$p" ] && sha256sum < "$p" || echo; done) | sha256sum; }

@test "prints the id for 42, Issue-42 and 42 --fork" {
  _cfg both
  mkdir "$DEVDOC/Issue-42"
  run --separate-stderr "$S" wid 42
  [ "$status" -eq 0 ] && [ "$output" = Issue-42 ] && [ "$stderr" = "" ]
  run --separate-stderr "$S" wid Issue-42
  [ "$status" -eq 0 ] && [ "$output" = Issue-42 ]
  mkdir "$DEVDOC/Issue-Fork-42"
  run --separate-stderr "$S" wid 42 --fork
  [ "$status" -eq 0 ] && [ "$output" = Issue-Fork-42 ]
  # a full id need not exist: it is printed as given (the step reports a missing dir)
  run --separate-stderr "$S" wid Issue-99
  [ "$status" -eq 0 ] && [ "$output" = Issue-99 ]
}

@test "fix, local-1, -- and ./x exit issue-not-token with empty stdout" {
  local t want n=0
  want="$(_code issue-not-token)"
  [ "$want" = 16 ]
  for t in fix local-1 -- ./x; do
    run --separate-stderr "$S" wid "$t"
    [ "$status" -eq "$want" ] && [ "$output" = "" ] || { echo "$t: $status '$output'"; false; }
    [ "$stderr" = "issue-resolve: '$t' is not an issue token (it starts the note)" ]
    n=$((n + 1))
  done
  [ "$n" -eq 4 ]
}

@test "not found and ambiguous exit their codes and name the ids" {
  _cfg both
  run --separate-stderr "$S" wid 42
  [ "$status" -eq "$(_code issue-not-found)" ] && [ "$output" = "" ]
  [ "$stderr" = "issue-resolve: '42' names no issue for wid (tried: Issue-42, Issue-Fork-42)"$'\n'"issue-resolve: if '42' starts a note, put -- before it" ]
  mkdir "$DEVDOC/Issue-42" "$DEVDOC/Issue-Fork-42"
  run --separate-stderr "$S" wid 42
  [ "$status" -eq "$(_code issue-ambiguous)" ] && [ "$output" = "" ]
  [[ "$stderr" == "issue-resolve: '42' is ambiguous for wid: Issue-42 and Issue-Fork-42 both exist."* ]]
}

@test "usage: one argument, four arguments, a third that is not a source flag, a flag after a full id -> 2" {
  mkdir "$DEVDOC/Issue-42"
  run --separate-stderr "$S" wid
  [ "$status" -eq 2 ]
  run --separate-stderr "$S" wid 42 --fork x
  [ "$status" -eq 2 ]
  run --separate-stderr "$S" wid 42 hello
  [ "$status" -eq 2 ]
  run --separate-stderr "$S" wid Issue-42 --fork
  [ "$status" -eq 2 ]
  [ "$stderr" = "issue-resolve: --origin and --fork apply only to a bare issue number, got 'Issue-42'" ]
  run --separate-stderr "$S" wid --fork
  [ "$status" -eq 2 ]
  run --separate-stderr "$S"
  [ "$status" -eq 2 ]
}

@test "unknown project -> 1" {
  run --separate-stderr "$S" nope 42
  [ "$status" -eq 1 ] && [ "$output" = "" ]
  [[ "$stderr" == *"unknown project 'nope'"* ]]
}

@test "empty project resolves like quarantine-check" {
  mkdir "$DEVDOC/Issue-42"
  run --separate-stderr env DEVAGENT_ACTIVE_PROJECT=wid "$S" '' 42
  [ "$status" -eq 0 ] && [ "$output" = Issue-42 ]
  # no project resolvable (two projects, no pointer): exit 1, nothing printed
  printf '\n[project.other]\ndevdoc_dir = "%s"\n' "$DEVDOC" >> "$DA_HOME/config.toml"
  run --separate-stderr "$S" '' 42
  [ "$status" -eq 1 ] && [ "$output" = "" ]
}

@test "writes nothing" {
  _cfg both
  printf 'active_issue = "Issue-7"\n' > "$DA_HOME/state/wid.toml"
  local before
  before="$(_tree)"
  run "$S" wid 42
  run "$S" wid fix
  run "$S" wid 42 hello
  [ "$(_tree)" = "$before" ]
  mkdir "$DEVDOC/Issue-42"; before="$(_tree)"
  run "$S" wid 42
  run "$S" wid 42 --fork
  [ "$(_tree)" = "$before" ]
  mkdir "$DEVDOC/Issue-Fork-42"; before="$(_tree)"
  run "$S" wid 42
  run "$S" wid Issue-42 --fork
  run "$S" nope 42
  [ "$(_tree)" = "$before" ]
}
