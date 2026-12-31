#!/usr/bin/env bats
# bats file_tags=gitbash
# #1098: a bare issue number (`42`) wherever a command takes an issue. Each
# entry point resolves it to the one existing full id before any guard keys on
# it, and acts exactly as with the full id; 14 names no issue, 15 more than one.
# The fixture is quarantine-fixture's project `wid` (Issue-7 active, Issue-8
# parked), with Issue-42 (and, per test, Issue-Fork-42) beside it.
# Exit codes are read by id through trust_exit_code. Test names stay ASCII
# (register Issue-1234).

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

setup() {
  qf_project
  S="$PLUGIN_ROOT/scripts"
  STATE="$DA_HOME/state/wid.toml"
  mkdir -p "$DEVDOC/Issue-42"
  NF="$(_code issue-not-found)" AMB="$(_code issue-ambiguous)"
  [ "$NF" = 14 ] && [ "$AMB" = 15 ]
}

teardown() { teardown_tmp_devagent_home; }

_code() { bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; trust_exit_code "$1"' _ "$1"; }

# _fork: configure the fork source (prefix Issue-Fork-) beside the origin.
_fork() {
  printf '\n[project.wid.issue_source_fork]\nbackend = "github"\nrepo = "acme/widgets-fork"\ndir_prefix = "Issue-Fork-"\n' >> "$DA_HOME/config.toml"
}

_mark() {
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#%s\nreason screen\nevent ? ?\n' \
    "${1##*-}" > "$1/QUARANTINE"
}

# _hash: the state file and the devdoc tree, names and bytes.
_hash() {
  (cd "$BATS_TEST_TMPDIR" && find "$DA_HOME/state" devDoc \( -type f -o -type d \) | LC_ALL=C sort \
    | while read -r p; do printf '%s ' "$p"; if [ -f "$p" ]; then sha256sum < "$p"; else echo; fi; done) | sha256sum
}

# ---- quarantine-check (the 16 skill-backed step commands + updatewbs) --------

@test "quarantine-check 42 == quarantine-check Issue-42" {
  local a b
  run --separate-stderr "$S/quarantine-check.sh" wid 42
  [ "$status" -eq 0 ] && [ "$stderr" = "" ]
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/quarantine-check.sh" wid Issue-42
  [ "$status" -eq 11 ]
  a="$stderr"
  run --separate-stderr "$S/quarantine-check.sh" wid 42
  [ "$status" -eq 11 ]
  b="$stderr"
  [ "$a" = "$b" ] && [[ "$a" == *"Issue-42"* || "$a" == *"#42"* ]]
}

@test "quarantine-check: -- 42 tests fail checks the active issue" {
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/quarantine-check.sh" wid -- 42 tests fail
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  _mark "$DEVDOC/Issue-7"
  run --separate-stderr "$S/quarantine-check.sh" wid -- 42 tests fail
  [ "$status" -eq 11 ]
}

@test "quarantine-check: fix the parser checks the active issue" {
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/quarantine-check.sh" wid fix the parser
  [ "$status" -eq 0 ]
  _mark "$DEVDOC/Issue-7"
  run --separate-stderr "$S/quarantine-check.sh" wid fix the parser
  [ "$status" -eq 11 ]
}

@test "quarantine-check: 42 --fork fix it checks Issue-Fork-42" {
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/quarantine-check.sh" wid 42 --fork fix it
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  _mark "$DEVDOC/Issue-Fork-42"
  run --separate-stderr "$S/quarantine-check.sh" wid 42 --fork fix it
  [ "$status" -eq 11 ]
}

@test "quarantine-check: --fork alone and Issue-42 --fork -> 2" {
  _fork
  run --separate-stderr "$S/quarantine-check.sh" wid --fork
  [ "$status" -eq 2 ]
  [ "$stderr" = "quarantine-check: --origin and --fork need a bare issue number before them" ]
  run --separate-stderr "$S/quarantine-check.sh" wid Issue-42 --fork
  [ "$status" -eq 2 ]
  [ "$stderr" = "quarantine-check: --origin and --fork apply only to a bare issue number, got 'Issue-42'" ]
}

@test "quarantine-check: ambiguous -> 15; not found -> 14; nothing written" {
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  local before
  before="$(_hash)"
  run --separate-stderr "$S/quarantine-check.sh" wid 42
  [ "$status" -eq "$AMB" ]
  [[ "$stderr" == "quarantine-check: '42' is ambiguous for wid: Issue-42 and Issue-Fork-42 both exist."* ]]
  run --separate-stderr "$S/quarantine-check.sh" wid 43
  [ "$status" -eq "$NF" ]
  [ "$stderr" = "quarantine-check: '43' names no issue for wid (tried: Issue-43, Issue-Fork-43)" ]
  [ "$(_hash)" = "$before" ]
}

# ---- resume and switch (the parked domain) ----------------------------------

# _park <id>...: make each id parked in state (beside qf_project's Issue-8).
_park() {
  local id
  for id in "$@"; do python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" "parked.$id" true; done
}

# _snap / _restore: the state file and the devdoc tree, for an A/B pair of runs.
_snap() { rm -rf "$BATS_TEST_TMPDIR/snap"; mkdir -p "$BATS_TEST_TMPDIR/snap"; cp -a "$DA_HOME/state" "$BATS_TEST_TMPDIR/devDoc" "$BATS_TEST_TMPDIR/snap/"; }
_restore() { rm -rf "$DA_HOME/state" "$BATS_TEST_TMPDIR/devDoc"; cp -a "$BATS_TEST_TMPDIR/snap/state" "$DA_HOME/state"; cp -a "$BATS_TEST_TMPDIR/snap/devDoc" "$BATS_TEST_TMPDIR/devDoc"; }

# _masked_hash: _hash with log timestamps masked (`- YYYY-MM-DD HH:MM`) and
# updated_at values dropped, so two runs a minute apart compare equal.
_masked_hash() {
  (cd "$BATS_TEST_TMPDIR" && find "$DA_HOME/state" devDoc -type f | LC_ALL=C sort | while read -r p; do
     printf '%s ' "$p"; sed -E -e 's/^- [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}/- T/' -e '/^updated_at = /d' "$p" | sha256sum
   done) | sha256sum
}

# _no_bare_keys: no all-digits key under [parked] or [context].
_no_bare_keys() {
  local t k
  for t in parked context; do
    while IFS= read -r k; do
      case "$k" in ''|*[!0-9]*) ;; *) echo "bare key $t.$k" >&2; return 1 ;; esac
    done < <(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" list-keys "$STATE" "$t" 2>/dev/null || true)
  done
}

@test "resume 42 == resume Issue-42" {
  _park Issue-42
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" active_issue ""
  printf -- '- [P]  0. pull\n' > "$DEVDOC/Issue-42/checklist.md"
  _snap
  local a_rc a_out a_err a_h
  run --separate-stderr "$S/resume.sh" wid Issue-42
  a_rc="$status" a_out="$output" a_err="$stderr" a_h="$(_masked_hash)"
  [ "$a_rc" -eq 0 ]
  _restore
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq "$a_rc" ] && [ "$output" = "$a_out" ] && [ "$stderr" = "$a_err" ] || { echo "rc=$status out=$output err=$stderr"; false; }
  [ "$(_masked_hash)" = "$a_h" ]
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-42 ]
  [[ "$stderr" != *"names no"* ]]
  _no_bare_keys
}

@test "resume/switch count only parked candidates" {
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  printf -- '- [P]  0. pull\n' > "$DEVDOC/Issue-Fork-42/checklist.md"
  # none parked -> 14, the parked wording, nothing written
  local before
  before="$(_hash)"
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq "$NF" ]
  [ "$stderr" = "resume: '42' names no parked issue for wid (tried: Issue-42, Issue-Fork-42)" ]
  run --separate-stderr "$S/switch.sh" wid 42
  [ "$status" -eq "$NF" ]
  [ "$stderr" = "switch: '42' names no parked issue for wid (tried: Issue-42, Issue-Fork-42)" ]
  [ "$(_hash)" = "$before" ]
  # both dirs exist, only the fork one parked -> the fork id
  _park Issue-Fork-42
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" active_issue ""
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-Fork-42 ]
  _no_bare_keys
}

@test "resume 42 with both parked -> 15, both ids listed; --fork and --origin resolve" {
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  _park Issue-42 Issue-Fork-42
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" active_issue ""
  _snap
  local before
  before="$(_hash)"
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq "$AMB" ]
  [[ "$stderr" == "resume: '42' is ambiguous for wid: Issue-42 and Issue-Fork-42 are both parked. Add --origin or --fork"* ]]
  [ "$(_hash)" = "$before" ]
  run --separate-stderr "$S/resume.sh" wid 42 --fork
  [ "$status" -eq 0 ]
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-Fork-42 ]
  _restore
  run --separate-stderr "$S/resume.sh" wid 42 --origin
  [ "$status" -eq 0 ]
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-42 ]
  _restore
  run --separate-stderr "$S/resume.sh" wid 42 --frok
  [ "$status" -eq 2 ]
  _no_bare_keys
}

@test "switch 42 parks the active issue and resumes Issue-42; a not-found target leaves the active issue untouched" {
  local before
  before="$(_hash)"
  run --separate-stderr "$S/switch.sh" wid 43
  [ "$status" -eq "$NF" ]
  [ "$(_hash)" = "$before" ]
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-7 ]
  _park Issue-42
  run --separate-stderr "$S/switch.sh" wid 42
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-42 ]
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" list-keys "$STATE" parked | grep -qx Issue-7
  _no_bare_keys
}

# Accepted (improve): resume counts only [parked] candidates, so a quarantined
# Issue-42 that is not parked is "no parked issue" (14) for the bare number and
# a quarantine (11) for the full id. Nothing is acted on either way.
@test "resume 42 with Issue-42 quarantined but not parked -> 14, resume Issue-42 -> 11" {
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq "$NF" ]
  run --separate-stderr "$S/resume.sh" wid Issue-42
  [ "$status" -eq 11 ]
}

# ---- the devdoc-dir commands (Task 7) ----------------------------------------

# _dir_ctx: Issue-42 gets a checklist, a recorded branch and an MR, so each
# full-id run reaches a line that names it (or, for comments, reads its mr_url).
_dir_ctx() {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" context.Issue-42.branch feat/42-answer
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" context.Issue-42.mr_url https://github.com/acme/widgets/pull/4242
  printf -- '- [ ]  0. pull\n' > "$DEVDOC/Issue-42/checklist.md"
}

# The ten script-backed devdoc-dir commands. The effect each full-id run shows:
# a refusal or line naming Issue-42; comments reads Issue-42's mr_url (the active
# Issue-7 has none); cleanup stops at the fixture's missing default_baseline
# before any output, so its effect is held in tests/cleanup.bats.
DIR_ROWS=(branch commit analyze comments mergemr mergetoall cleanup ship park revise)

@test "bare number: every dir command acts as with the full id" {
  _dir_ctx
  _snap
  local s a_rc a_out a_err a_h act bad="" n=0
  for s in "${DIR_ROWS[@]}"; do
    run --separate-stderr "$S/$s.sh" wid
    act="$stderr"
    _restore
    run --separate-stderr "$S/$s.sh" wid Issue-42
    a_rc="$status" a_out="$output" a_err="$stderr" a_h="$(_masked_hash)"
    _restore
    run --separate-stderr "$S/$s.sh" wid 42
    [ "$status" = "$a_rc" ] && [ "$output" = "$a_out" ] && [ "$stderr" = "$a_err" ] \
      || bad+=" $s:differs(rc=$status/$a_rc err=$stderr)"
    [ "$(_masked_hash)" = "$a_h" ] || bad+=" $s:hash"
    [[ "$stderr" != *"names no"* ]] || bad+=" $s:not-found"
    case "$s" in
      cleanup) ;;
      comments) [ "$stderr" != "$act" ] || bad+=" $s:acted-on-active" ;;
      *) [[ "$stderr$output" == *Issue-42* ]] || bad+=" $s:no-Issue-42" ;;
    esac
    _no_bare_keys || bad+=" $s:bare-key"
    _restore
    n=$((n + 1))
  done
  [ -z "$bad" ] || { echo "rows:$bad" >&2; false; }
  [ "$n" -eq 10 ]
}

@test "bare number: dir commands take --origin/--fork after the number and in their own parsers" {
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  printf -- '- [ ]  0. pull\n' > "$DEVDOC/Issue-Fork-42/checklist.md"
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" context.Issue-Fork-42.branch feat/42-fork
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" context.Issue-42.branch feat/42-answer
  printf -- '- [ ]  0. pull\n' > "$DEVDOC/Issue-42/checklist.md"
  _snap
  run --separate-stderr "$S/park.sh" wid 42 --reason x
  [ "$status" -eq "$AMB" ]
  _restore
  run --separate-stderr "$S/park.sh" wid --reason x 42 --fork
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" list-keys "$STATE" parked | grep -qx Issue-Fork-42
  _restore
  run --separate-stderr "$S/park.sh" wid 42 --reason x --fork
  [ "$status" -eq 2 ]
  run --separate-stderr "$S/park.sh" wid --fork
  [ "$status" -eq 2 ]
  run --separate-stderr "$S/revise.sh" wid 42 --fork --no-chain
  [[ "$stderr" == *"Issue-Fork-42/revisions/r1/comments.md"* ]] || { echo "$stderr"; false; }
  run --separate-stderr "$S/revise.sh" wid 42 --frok
  [ "$status" -eq 2 ]
  run --separate-stderr "$S/ship.sh" wid 42 --fork --strict-deps
  [[ "$stderr" == *"Issue-Fork-42"* ]] || { echo "$stderr"; false; }
  run --separate-stderr "$S/ship.sh" wid 42 --strict-deps --origin
  [[ "$stderr" == *"/Issue-42/"* ]] || { echo "$stderr"; false; }
  run --separate-stderr "$S/branch.sh" wid 42 --frok
  [ "$status" -eq 2 ]
  [ "$stderr" = "branch: unknown option '--frok' after a bare issue number (expected --origin or --fork)" ]
  _no_bare_keys
}

@test "bare number: dir commands -> 14 / 15 and nothing written" {
  local s before bad=""
  before="$(_hash)"
  for s in "${DIR_ROWS[@]}"; do
    run --separate-stderr "$S/$s.sh" wid 43
    [ "$status" -eq "$NF" ] || bad+=" $s:nf=$status"
    [ "$stderr" = "$s: '43' names no issue for wid (tried: Issue-43)" ] || bad+=" $s:nf-text"
  done
  [ "$(_hash)" = "$before" ] || bad+=" nf:hash"
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  before="$(_hash)"
  for s in "${DIR_ROWS[@]}"; do
    DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/$s.sh" wid 42
    [ "$status" -eq "$AMB" ] || bad+=" $s:amb=$status"
  done
  [ "$(_hash)" = "$before" ] || bad+=" amb:hash"
  [ -z "$(find "$DEVDOC" -name STUCK)" ] || bad+=" stuck"
  [ -z "$bad" ] || { echo "rows:$bad" >&2; false; }
}

# ---- catchup, history, depends, milestones (Task 8) ---------------------------

_cfg_set() { python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" "$1" "$2"; }

@test "catchup 42 prints Catchup: wid / Issue-42" {
  run --separate-stderr "$S/catchup.sh" wid 42
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "${lines[0]}" = "═══ Catchup: wid / Issue-42 ═══" ]
  run --separate-stderr "$S/catchup.sh" wid 42 --frok
  [ "$status" -eq 2 ]
  run --separate-stderr "$S/catchup.sh" wid 43
  [ "$status" -eq "$NF" ]
  [ "$stderr" = "catchup: '43' names no issue for wid (tried: Issue-43)" ]
}

@test "catchup ../x and history ../x are refused and read nothing outside the devdoc" {
  mkdir -p "$BATS_TEST_TMPDIR/devDoc/x"
  printf '# OUTSIDE-SENTINEL\n' > "$BATS_TEST_TMPDIR/devDoc/x/issue.md"
  printf -- '- [ ]  0. pull\n\n## Log\n- 2026-01-01 00:00  pull: OUTSIDE-SENTINEL\n' > "$BATS_TEST_TMPDIR/devDoc/x/checklist.md"
  run --separate-stderr "$S/catchup.sh" wid ../x
  [ "$status" -eq 1 ]
  [ "$stderr" = "catchup.sh: invalid issue id '../x' (allowed: A-Za-z0-9 _ -)" ] || { echo "$stderr"; false; }
  [[ "$output$stderr" != *OUTSIDE-SENTINEL* ]]
  run --separate-stderr "$S/history.sh" --project wid ../x
  [ "$status" -eq 2 ]
  [ "$stderr" = "history: invalid issue id '../x' (allowed: A-Za-z0-9 _ -)" ] || { echo "$stderr"; false; }
  [[ "$output$stderr" != *OUTSIDE-SENTINEL* ]]
}

@test "history 42 == history Issue-42" {
  printf -- '- [x]  0. pull\n\n## Log\n- 2026-01-02 03:04  pull: fetched 42\n' > "$DEVDOC/Issue-42/checklist.md"
  run --separate-stderr "$S/history.sh" --project wid Issue-42
  [ "$status" -eq 0 ] && [[ "$output" == *"fetched 42"* ]]
  local a="$output"
  run --separate-stderr "$S/history.sh" --project wid 42
  [ "$status" -eq 0 ] && [ "$output" = "$a" ]
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  run --separate-stderr "$S/history.sh" --project wid 42 --origin
  [ "$status" -eq 0 ] && [ "$output" = "$a" ]
  run --separate-stderr "$S/history.sh" --project wid --frok 42
  [ "$status" -eq 2 ]
  run --separate-stderr "$S/history.sh" --project wid 42 --frok
  [ "$status" -eq 2 ]
  run --separate-stderr "$S/history.sh" --project wid 42
  [ "$status" -eq "$AMB" ]
}

@test "history and depends resolve a bare number in the DEVAGENT_TEST_DEVDOC tree" {
  local alt="$BATS_TEST_TMPDIR/altdoc"
  mkdir -p "$alt/Issue-42"
  printf -- '- [x]  0. pull\n\n## Log\n- 2026-01-02 03:04  pull: ALT-TREE\n' > "$alt/Issue-42/checklist.md"
  rm -rf "$DEVDOC/Issue-42"
  DEVAGENT_TEST_DEVDOC="$alt" run --separate-stderr "$S/history.sh" --project wid 42
  [ "$status" -eq 0 ] && [[ "$output" == *ALT-TREE* ]] || { echo "rc=$status $stderr"; false; }
  _fork
  mkdir -p "$DEVDOC/Issue-Fork-42"
  DEVAGENT_TEST_DEVDOC="$alt" run --separate-stderr "$S/depends.sh" --project wid 42 on Issue-7
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "recorded: Issue-42 depends on Issue-7" ]
}

@test "depends 42 on 43, neither pulled, records the default-source ids" {
  rm -rf "$DEVDOC/Issue-42"
  local f="$DA_HOME/state/wid.depends.toml"
  run --separate-stderr "$S/depends.sh" --project wid 42 on 43
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "recorded: Issue-42 depends on Issue-43" ]
  grep -qx '\[Issue-42\]' "$f"
  grep -q '"Issue-43"' "$f"
  run grep -qE '^\[[0-9]+\]' "$f"   # no bare-number table (1: no match, not an error)
  [ "$status" -eq 1 ]
  # default_issue_source = "fork" records the fork ids
  rm -f "$f"
  _fork
  _cfg_set project.wid.default_issue_source fork
  run --separate-stderr "$S/depends.sh" --project wid 42 on 43
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "recorded: Issue-Fork-42 depends on Issue-Fork-43" ]
  run --separate-stderr "$S/depends.sh" --project wid 44 --origin on 45 --fork
  [ "$output" = "recorded: Issue-44 depends on Issue-Fork-45" ] || { echo "$output $stderr"; false; }
  run --separate-stderr "$S/depends.sh" --project wid 44 on --fork 45
  [ "$status" -eq 2 ]
  # a source flag in A's place is refused too, never recorded as a node
  run --separate-stderr "$S/depends.sh" --project wid --fork on 43
  [ "$status" -eq 2 ]
  run grep -qF -- '--fork' "$f"
  [ "$status" -eq 1 ]
}

@test "depends 42 on Issue-42 is a self-dependency (3); both 42 dirs -> 15, nothing recorded" {
  run --separate-stderr "$S/depends.sh" --project wid 42 on Issue-42
  [ "$status" -eq 3 ]
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/depends.sh" --project wid 42 on 43
  [ "$status" -eq "$AMB" ]
  [ ! -s "$DA_HOME/state/wid.depends.toml" ]
  [ -z "$(find "$DEVDOC" -name STUCK)" ]
}

# The fixture names no code backend, so each edge shows as a row with no stub.
@test "depends check 42 reads the edges 42 on 43 recorded; two 42 dirs -> 15" {
  local row=$'\tunknown\tdependencies are not decided on the (none) code backend'
  "$S/depends.sh" --project wid 42 on 43
  run --separate-stderr "$S/depends.sh" --project wid check 42
  [ "$status" -eq 3 ] || { echo "rc=$status $stderr"; false; }
  [ "$output" = "Issue-43$row" ]
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/depends.sh" --project wid check 42
  [ "$status" -eq "$AMB" ]
  [ -z "$output" ]
  run --separate-stderr "$S/depends.sh" --project wid check 42 --origin
  [ "$status" -eq 3 ]
  [ "$output" = "Issue-43$row" ]
  run --separate-stderr "$S/depends.sh" --project wid check 42 --fork
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ---- cross-command proofs (Task 9) -------------------------------------------

# The 18 ISSUE_RESOLVE_POINTS, each with its argv (%s is the issue token).
declare -gA PT_ARGV=(
  [quarantine-check]="wid %s" [resume]="wid %s" [switch]="wid %s" [branch]="wid %s"
  [commit]="wid %s" [analyze]="wid %s" [comments]="wid %s" [mergemr]="wid %s"
  [mergetoall]="wid %s" [cleanup]="wid %s" [ship]="wid %s" [park]="wid %s"
  [revise]="wid %s --no-chain" [catchup]="wid %s" [history]="--project wid %s"
  [depends]="--project wid %s on Issue-8" [milestones]="wid --issue %s"
  [next]="wid %s"
)
# The unguarded readers among them.
PT_READERS="catchup history milestones"

_points() { bash -c 'source "$PLUGIN_ROOT/scripts/lib/issue-resolve.sh"; printf "%s\n" "${ISSUE_RESOLVE_POINTS[@]}"' | sort; }

# _run_pt <root> <script> <token> [env...]: run one point with its argv.
_run_pt() {
  local root="$1" s="$2" tok="$3"; shift 3
  # shellcheck disable=SC2086  # argv words
  run --separate-stderr env "$@" timeout 60 bash "$root/scripts/$s.sh" ${PT_ARGV[$s]//%s/$tok}
}

@test "points: PT_ARGV covers ISSUE_RESOLVE_POINTS exactly" {
  [ "$(printf '%s\n' "${!PT_ARGV[@]}" | sort)" = "$(_points)" ]
  [ "$(_points | wc -l)" -eq 18 ]
}

@test "quarantine holds for a bare number (#1098 AC)" {
  _mark "$DEVDOC/Issue-42"
  _park Issue-42
  _snap
  local s a h0 bad="" n=0
  h0="$(_hash)"
  for s in $(_points); do
    [[ " $PT_READERS " != *" $s "* ]] || continue
    _restore
    _run_pt "$PLUGIN_ROOT" "$s" Issue-42
    [ "$status" -eq 11 ] || { bad+=" $s:full=$status"; continue; }
    a="$stderr"
    _restore
    _run_pt "$PLUGIN_ROOT" "$s" 42
    [ "$status" -eq 11 ] || bad+=" $s:bare=$status"
    [ "$stderr" = "$a" ] || bad+=" $s:stderr"
    [ "$(_hash)" = "$h0" ] || bad+=" $s:changed"
    n=$((n + 1))
  done
  [ -z "$bad" ] || { echo "rows:$bad" >&2; false; }
  [ "$n" -eq 15 ]
  # control: unmarked, no bare run is a quarantine
  rm "$DEVDOC/Issue-42/QUARANTINE"
  _snap
  for s in $(_points); do
    _restore
    _run_pt "$PLUGIN_ROOT" "$s" 42
    [ "$status" -ne 11 ] || bad+=" $s:control"
  done
  [ -z "$bad" ] || { echo "control:$bad" >&2; false; }
}

@test "a full id adds no _toml.py start (#1098 AC)" {
  . "$PLUGIN_ROOT/tests/lib/python3-spawn-log.bash"
  local copy="$BATS_TEST_TMPDIR/copy" log="$BATS_TEST_TMPDIR/py.log" s t c bad="" n=0
  mkdir -p "$copy"
  cp -a "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/templates" "$PLUGIN_ROOT/commands" "$PLUGIN_ROOT/libexec" "$copy/"
  # the copy's resolver keeps issue_token_class, the flag parse and the
  # non-digits path; a bare number expands with no config read and no probe
  cat >> "$copy/scripts/lib/issue-resolve.sh" <<'STUB'
issue_resolve() {
  local tok="${3-}" next="${4-}"
  IRES_ID="" IRES_FLAG="" IRES_TOOK_FLAG=0 IRES_TRIED=() IRES_FOUND=() IRES_ERR=""
  _ires_need
  if [ -n "$next" ]; then issue_source_take_flag "$next" || { IRES_ERR="$ISRC_ERR"; return 2; }; fi
  if issue_token_digits "$tok"; then IRES_ID="Issue-$tok"; else IRES_ID="$tok"; fi
  return 0
}
STUB
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$log"
  _park Issue-42
  _snap
  _count() { grep -c '_toml\.py' "$log" || true; }
  for s in $(_points); do
    _restore; : > "$log"
    _run_pt "$PLUGIN_ROOT" "$s" Issue-42 -u PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT -u DEVAGENT_ROOT PATH="$BATS_TEST_TMPDIR/shim:$PATH"
    t="$(_count)"
    _restore; : > "$log"
    _run_pt "$copy" "$s" Issue-42 -u PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT -u DEVAGENT_ROOT PATH="$BATS_TEST_TMPDIR/shim:$PATH"
    c="$(_count)"
    [ "$t" = "$c" ] || bad+=" $s:tree=$t,copy=$c"
    n=$((n + 1))
  done
  [ -z "$bad" ] || { echo "rows:$bad" >&2; false; }
  [ "$n" -eq 18 ]
  # control: a bare number with nothing local costs the tree a read the stub
  # skips (and proves the copy loaded its own lib)
  _restore; : > "$log"
  _run_pt "$PLUGIN_ROOT" depends 43 -u PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT -u DEVAGENT_ROOT PATH="$BATS_TEST_TMPDIR/shim:$PATH"
  t="$(_count)"
  _restore; : > "$log"
  _run_pt "$copy" depends 43 -u PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT -u DEVAGENT_ROOT PATH="$BATS_TEST_TMPDIR/shim:$PATH"
  c="$(_count)"
  [ "$t" -gt "$c" ] || { echo "control: tree=$t copy=$c" >&2; false; }
}

# The 23 id-taking helpers the model calls with a resolved id (D3), argv as
# tests/quarantine-guard.bats's id-taking census. answer (#964) is operator-only
# and takes the full id.
declare -gA HELPER_ARGV=(
  [analyze-static]="wid %s" [answer]="wid %s 01 a" [analyze-shellcheck]="wid %s" [analyze-sanitizers]="wid %s"
  [claims-check]="wid %s" [evidence-stamp]="wid %s" [hold]="wid %s --step scope --no-ask"
  [oneshot-zerodiff]="wid %s" [preship-deferred]="wid %s" [preship-evidence]="wid %s"
  [preship-verified-head]="pin wid %s" [rebaseline]="wid %s" [rederive]="wid %s"
  [run-suite]="wid %s" [spike]="create wid %s" [wbs-estimate]="confirm wid %s"
  [born-red]="wid %s" [record-scope]="wid %s" [transition-draft-start]="wid %s"
  [redraft]="wid %s"
  [review-wave]="wid %s mode"
  [post]="wid %s --kind comment --target acme/widget#5 --file x --review y"
  [post-draft]="wid %s --edit edit-improve-5 --target acme/widget#5"
)

@test "the helper scripts refuse a bare number and write nothing" {
  local derived want s bad="" h0 n=0
  # the id-taking set, derived as tests/quarantine-guard.bats derives it
  derived="$(grep -lE '^quarantine_(guard|guard_marker) "[^"]+" "[^"]+" "[^"]+' \
      "$PLUGIN_ROOT"/scripts/*.sh "$PLUGIN_ROOT"/scripts/capture/*.sh "$PLUGIN_ROOT"/libexec/*.sh \
    | xargs -n1 basename | sed 's/\.sh$//' | sort)"
  want="$( { _points | grep -vxE "$(echo $PT_READERS depends | tr ' ' '|')"; printf '%s\n' "${!HELPER_ARGV[@]}"; echo sync; } | sort)"
  [ "$derived" = "$want" ] || { diff <(echo "$want") <(echo "$derived") >&2; false; }
  [ "$(echo "$want" | wc -l)" -eq 38 ]   # 14 converted + 23 helpers + sync
  _snap
  h0="$(_hash)"
  for s in $(printf '%s\n' "${!HELPER_ARGV[@]}" | sort); do
    _restore
    # shellcheck disable=SC2086  # argv words
    run --separate-stderr timeout 60 bash "$PLUGIN_ROOT/scripts/$s.sh" ${HELPER_ARGV[$s]//%s/42}
    [ "$status" -ne 0 ] || bad+=" $s:rc0"
    [ "$status" -ne 124 ] || bad+=" $s:timeout"
    [[ "$stderr" != *QUARANTINED* ]] || bad+=" $s:QUARANTINED"
    [ "$(_hash)" = "$h0" ] || bad+=" $s:changed"
    n=$((n + 1))
  done
  [ -z "$bad" ] || { echo "rows:$bad" >&2; false; }
  [ "$n" -eq 23 ]
}

# _no_stuck: no STUCK under the devdoc, and state/watchdog holds at most the
# session's one empty script file (#932).
_no_stuck() {
  local tree
  [ -z "$(find "$BATS_TEST_TMPDIR/devDoc" -name STUCK)" ] || { echo "STUCK written" >&2; return 1; }
  tree="$(cd "$DA_HOME/state" && find watchdog 2>/dev/null | sort | xargs)"
  case "$tree" in ""|"watchdog watchdog/sid-1098 watchdog/sid-1098/script") ;; *) echo "watchdog: $tree" >&2; return 1 ;; esac
  rm -rf "$DA_HOME/state/watchdog"
}

@test "no bare-number refusal writes a STUCK" {
  local s bad="" n=0
  local -a u=(DEVAGENT_UNATTENDED=1 CLAUDE_CODE_SESSION_ID=sid-1098)
  _snap
  # 14: a number naming nothing, every point. depends and milestones (the
  # default domain, D4) name the default source's issue instead: exit 0.
  for s in $(_points); do
    _restore
    _run_pt "$PLUGIN_ROOT" "$s" 43 "${u[@]}"
    case "$s" in
      depends|milestones) [ "$status" -eq 0 ] || bad+=" $s:default=$status" ;;
      *) [ "$status" -eq "$NF" ] || bad+=" $s:nf=$status" ;;
    esac
    _no_stuck || bad+=" $s:nf-stuck"
    n=$((n + 1))
  done
  # 15: a number naming two (parked twice for resume/switch)
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  _park Issue-42 Issue-Fork-42
  _snap
  for s in $(_points); do
    _restore
    _run_pt "$PLUGIN_ROOT" "$s" 42 "${u[@]}"
    [ "$status" -eq "$AMB" ] || bad+=" $s:amb=$status"
    [[ "$stderr" == *"Unattended session: stop here. No issue was resolved, so write no STUCK." ]] || bad+=" $s:amb-text"
    _no_stuck || bad+=" $s:amb-stuck"
    n=$((n + 1))
  done
  # 2: an unreadable [parked] (resume, switch); a default source with no
  # dir_prefix (depends, milestones)
  _restore
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$STATE" parked
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" parked x
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" list-keys "$STATE" parked
  [ "$status" -eq 3 ]   # a non-table [parked]: the resolver's rc 2 leg
  for s in resume switch; do
    _run_pt "$PLUGIN_ROOT" "$s" 42 "${u[@]}"
    [ "$status" -eq 2 ] || bad+=" $s:parked-rc=$status"
    _no_stuck || bad+=" $s:parked-stuck"
    n=$((n + 1))
  done
  _restore
  rm -rf "$DEVDOC/Issue-42" "$DEVDOC/Issue-Fork-42"
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.wid.default_issue_source fork
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/config.toml" project.wid.issue_source_fork.dir_prefix
  for s in depends milestones; do
    _run_pt "$PLUGIN_ROOT" "$s" 42 "${u[@]}"
    [ "$status" -eq 2 ] || bad+=" $s:default-rc=$status"
    _no_stuck || bad+=" $s:default-stuck"
    n=$((n + 1))
  done
  [ -z "$bad" ] || { echo "rows:$bad" >&2; false; }
  [ "$n" -eq 40 ]
}

# Every command and skill file, classified. script:<name> is script-backed (its
# script resolves: it is in ISSUE_RESOLVE_POINTS); model is model-side (its
# Workflow lead is quarantine-check's LEAD and its Argument parsing section
# defers to commands/draft.md); out:<reason>; none is no issue slot.
declare -gA SLOT_CLASS=(
  [commands/analyze.md]=script:analyze [commands/branch.md]=script:branch
  [commands/catchup.md]=script:catchup [commands/cleanup.md]=script:cleanup
  [commands/comments.md]=script:comments [commands/commit.md]=script:commit
  [commands/depends.md]=script:depends [commands/history.md]=script:history
  [commands/mergemr.md]=script:mergemr [commands/mergetoall.md]=script:mergetoall
  [commands/milestones.md]=script:milestones [commands/park.md]=script:park
  [commands/resume.md]=script:resume [commands/revise.md]=script:revise
  [commands/switch.md]=script:switch [skills/ship/SKILL.md]=script:ship
  [skills/next/SKILL.md]=script:next
  [commands/draft.md]=model [commands/draftmr.md]=model [commands/document.md]=model
  [commands/impact.md]=model [commands/implement.md]=model [commands/improve.md]=model
  [commands/lessonslearned.md]=model [commands/preship.md]=model [commands/prune.md]=model
  [commands/quality.md]=model [commands/redmr.md]=model [commands/review.md]=model
  [commands/scope.md]=model [commands/tighten.md]=model [commands/spike.md]=model
  [commands/research.md]=model [commands/updatewbs.md]=model
  [commands/checklist-advance.md]="out:a path" [commands/checklist-init.md]="out:a path"
  [commands/checklist-log.md]="out:a path" [commands/checklist-mark.md]="out:a path"
  [commands/checklist-stuck.md]="out:a path" [commands/checklist-unstuck.md]="out:a path"
  [commands/pull.md]="out:its own number form"
  [commands/launch.md]="out:its own number form, an origin issue on the target (#1154)"
  [commands/answer.md]="out:operator-only, a full id (#964)"
)

@test "every command with an issue slot is classified" {
  local f c h lead bad="" ns=0 nm=0 pts
  pts=" $(_points | xargs) "
  local LEAD
  LEAD="$(sed -n "s/^LEAD='\(.*\)'$/\1/p" "$PLUGIN_ROOT/tests/quarantine-commands.bats" | sed "s/'\\\\''/'/g")"
  [ -n "$LEAD" ]
  for f in "$PLUGIN_ROOT"/commands/*.md "$PLUGIN_ROOT"/skills/*/SKILL.md; do
    f="${f#"$PLUGIN_ROOT/"}"
    c="${SLOT_CLASS[$f]:-none}"
    h="$(sed -n 's/^argument-hint: *//p' "$PLUGIN_ROOT/$f" | head -n 1)"
    case "$c" in
      script:*) ns=$((ns + 1)); [[ "$pts" == *" ${c#script:} "* ]] || bad+=" $f:not-a-point" ;;
      model)
        nm=$((nm + 1))
        if [ "$f" != commands/draft.md ]; then
          awk '/^## Argument parsing/{on=1; next} /^## /{on=0} on' "$PLUGIN_ROOT/$f" | grep -q 'commands/draft.md' || bad+=" $f:no-draft-pointer"
        fi
        lead="$(awk '/^## Workflow/{on=1; next} on && NF {print; exit}' "$PLUGIN_ROOT/$f")"
        [ "$lead" = "$LEAD" ] || bad+=" $f:lead" ;;
      out:*) ;;
      none)
        # no slot: the hint names no issue (capture's [issue|epic] is a kind)
        ! grep -qE '(<|\[)(parked-)?issue(-dir|-id|-num)?(>|\]| )|Issue-N|<A>' <<<"$h" || bad+=" $f:unclassified-slot" ;;
    esac
  done
  # the table names only files that exist
  for f in "${!SLOT_CLASS[@]}"; do [ -f "$PLUGIN_ROOT/$f" ] || bad+=" $f:missing"; done
  [ -z "$bad" ] || { echo "rows:$bad" >&2; false; }
  [ "$ns" -eq 17 ] && [ "$nm" -eq 17 ]
}

@test "a refused host keeps exit 9 for a bare number" {
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' \
    'worker_identities = ["github:1001"]' 'trusted_approvers = ["github:1001"]' 'quarantine = "devagent:quarantine"'
  _park Issue-42
  local s
  for s in resume park quarantine-check; do
    run --separate-stderr "$S/$s.sh" wid 42
    [ "$status" -eq 9 ] || { echo "$s: rc=$status $stderr"; false; }
    run --separate-stderr "$S/$s.sh" wid 43
    [ "$status" -eq 9 ] || { echo "$s (43): rc=$status $stderr"; false; }
  done
}
