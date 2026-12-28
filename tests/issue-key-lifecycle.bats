#!/usr/bin/env bats
# #1363: verified_head, verified_by and preship_pin_head belong to one issue. They are
# saved, restored and reset with it on every path that changes the active issue (park,
# pull, resume, switch, the quarantine guard), so a resumed issue reads its own values
# and a new one reads none. tests/cleanup.bats has the leg through the real cleanup.sh,
# tests/preship-verified-head.bats a pinned preship across a park, and
# tests/mergemr-rules.bats the stop that mergemr gives. tests/issue-key-coverage.bats
# checks that no key a script writes is missing from the two lists.
load 'lib/bats-helpers'

A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
PIN_A=cccccccccccccccccccccccccccccccccccccccc
PIN_B=dddddddddddddddddddddddddddddddddddddddd

setup() {
  setup_tmp_devagent_home
  STUB_BIN="$BATS_TEST_TMPDIR/bin"
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/volk"
  mkdir -p "$STUB_BIN" "$DEVDOC/Issue-1" "$DEVDOC/Issue-2"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$STUB_BIN/gh"
  chmod +x "$STUB_BIN/gh"
  export PATH="$STUB_BIN:$PATH" GH_STUB_CASE=standard
  cat > "$DA_HOME/config.toml" <<EOF
[project.volk]
source_dir = "$BATS_TEST_TMPDIR/volk"
devdoc_dir = "$DEVDOC"
default_baseline = "origin/main"

[project.volk.issue_source]
backend = "github"
repo = "gnuradio/volk"
dir_prefix = "Issue-"
EOF
  local l n
  for l in paths io config state quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
  for n in 1 2; do
    printf '%s\n' '# Issue' '' '## Revision 1' '' '- [ ]  0. pull' '- [ ]  2. draft' \
      '- [ ] 23. cleanup' '' '## Log' > "$DEVDOC/Issue-$n/checklist.md"
  done
  state_init volk
  state_set_many volk str active_issue Issue-1 str issue_dir "$DEVDOC/Issue-1"
  # A function this file calls and the tree lacks must fail here, not pass for a red.
  declare -F state_issue_set_many state_issue_get state_issue_forget state_cleanup_finish \
    state_pull_promote state_resume_promote_restore _state_toml _quarantine_clear_slot >/dev/null
}

teardown() { teardown_tmp_devagent_home; }

# _passes <issue> <head> <record|forward> <pin>: a preship recorded <head>, and a later
# one has pinned <pin> and is still running. The triplets are those of
# scripts/preship-verified-head.sh; `record` empties the pin, so the pin comes second.
_passes() {
  case "$3" in
    record)  state_issue_set_many volk "$1" str verified_head "$2" str preship_pin_head "" str verified_by preship ;;
    forward) state_issue_set_many volk "$1" str verified_head "$2" str verified_by forward ;;
  esac
  state_issue_set_many volk "$1" str preship_pin_head "$4"
}

# The three values, as `head|by|pin`: _of <issue> as a step script reads them, _slot from
# the project-level copies.
_of() {
  printf '%s|%s|%s\n' "$(state_issue_get volk "$1" verified_head)" \
    "$(state_issue_get volk "$1" verified_by)" "$(state_issue_get volk "$1" preship_pin_head)"
}
_slot() {
  printf '%s|%s|%s\n' "$(state_get volk verified_head || true)" \
    "$(state_get volk verified_by || true)" "$(state_get volk preship_pin_head || true)"
}

# _eq <got> <want>
_eq() { [ "$1" = "$2" ] || { printf 'got:  [%s]\nwant: [%s]\n' "$1" "$2" >&2; return 1; }; }

# _sh <script> <args>...: a real script, which must succeed.
_sh() {
  local s="$1"; shift
  run bash "$PLUGIN_ROOT/scripts/$s" "$@"
  [ "$status" -eq 0 ] || { printf '%s: exit %s: %s\n' "$s" "$status" "$output" >&2; return 1; }
}

# _second_finishes <record|forward>: the active Issue-2 has its own preship and is cleaned up.
_second_finishes() {
  _passes Issue-2 "$B" "$1" "$PIN_B"
  state_issue_forget volk Issue-2
  state_cleanup_finish volk
}

# _parked_and_back <record|forward> <the other>: Issue-1 records, is parked by hand, and is
# resumed after Issue-2 finished.
_parked_and_back() {
  _passes Issue-1 "$A" "$1" "$PIN_A"
  _of_1="$(_of Issue-1)"
  [[ "$_of_1" =~ ^[^|]+\|[^|]+\|[^|]+$ ]]     # nothing below compares empty with empty
  _sh park.sh volk
  state_pull_promote volk Issue-2 "$DEVDOC/Issue-2"
  _second_finishes "$2"
  _sh resume.sh volk Issue-1
}

@test "#1363 park, another issue finishes, resume: a head from record comes back" {
  _parked_and_back record forward
  _eq "$(_of Issue-1)" "$A|preship|$PIN_A"
}

@test "#1363 park, another issue finishes, resume: a head from forward comes back" {
  _parked_and_back forward record
  _eq "$(_of Issue-1)" "$A|forward|$PIN_A"
}

@test "#1363 displaced by a pull: the new issue reads empty, and resume restores the first" {
  _passes Issue-1 "$A" forward "$PIN_A"
  _sh pull.sh volk 2
  _eq "$(state_get volk active_issue)" Issue-2
  _eq "$(_of Issue-2)" "||"
  _eq "$(_slot)" "||"
  _second_finishes record
  _sh resume.sh volk Issue-1
  _eq "$(_of Issue-1)" "$A|forward|$PIN_A"
}

@test "#1363 displaced by a pull: re-pulling the first restores it" {
  _passes Issue-1 "$A" forward "$PIN_A"
  _sh pull.sh volk 2
  _second_finishes record
  _sh pull.sh volk 1
  _eq "$(state_get volk active_issue)" Issue-1
  _eq "$(_of Issue-1)" "$A|forward|$PIN_A"
}

@test "#1363 displaced by a resume: neither issue reads the other's values" {
  _sh park.sh volk Issue-2
  _passes Issue-1 "$A" forward "$PIN_A"
  _sh resume.sh volk Issue-2
  _eq "$(state_get volk active_issue)" Issue-2
  _eq "$(_of Issue-2)" "||"
  _second_finishes record
  _sh resume.sh volk Issue-1
  _eq "$(_of Issue-1)" "$A|forward|$PIN_A"
}

@test "#1363 switch keeps the values with the issue" {
  _sh park.sh volk Issue-2
  _passes Issue-1 "$A" forward "$PIN_A"
  _sh switch.sh volk Issue-2
  _eq "$(_of Issue-2)" "||"
  _second_finishes record
  _sh resume.sh volk Issue-1
  _eq "$(_of Issue-1)" "$A|forward|$PIN_A"
}

@test "#1363 recorded while not active, then an unpinned resume keeps them" {
  _sh park.sh volk
  _eq "$(state_get volk active_issue || true)" ""
  _passes Issue-1 "$A" forward "$PIN_A"
  _sh resume.sh volk Issue-1
  _eq "$(_of Issue-1)" "$A|forward|$PIN_A"
}

@test "#1363 an issue parked by an older version resumes with all three empty" {
  # The table such a park left: none of the three keys, over another issue's values.
  _state_toml transact "$(state_path volk)" \
    --set str context.Issue-1.branch fix/1-x str context.Issue-1.preship_verdict_head "$A" \
          bool parked.Issue-1 true str active_issue "" str issue_dir "" \
          str verified_head "$B" str verified_by forward str preship_pin_head "$PIN_B"
  _sh resume.sh volk Issue-1
  _eq "$(_of Issue-1)" "||"
  _eq "$(_slot)" "||"
  _eq "$(state_issue_get volk Issue-1 branch)" fix/1-x
  _eq "$(state_issue_get volk Issue-1 preship_verdict_head)" "$A"
}

@test "#1363 the quarantine guard saves and clears them" {
  _passes Issue-1 "$A" forward "$PIN_A"
  _quarantine_clear_slot volk Issue-1 "$DEVDOC/Issue-1"
  _eq "$(state_get volk active_issue || true)" ""
  _eq "$(_slot)" "||"
  _eq "$(_of Issue-1)" "$A|forward|$PIN_A"
}

# _value <key>: the value the next test gives a key.
_value() { case "$1" in revision|last_step) echo 7 ;; *) echo "v-$1" ;; esac; }

@test "#1363 every listed key is saved, restored and reset" {
  local k typ
  local -a all=()
  for k in $STATE_ISSUE_KEYS; do
    typ=str
    case "$k" in revision|last_step) typ=int ;; esac
    all+=("$typ" "$k" "$(_value "$k")")
  done
  [ "${#all[@]}" -ge 60 ]      # 20 keys: the loops below have something to check
  state_issue_set_many volk Issue-1 "${all[@]}"

  state_pull_promote volk Issue-2 "$DEVDOC/Issue-2" Issue-1
  for k in $STATE_ISSUE_KEYS; do
    _eq "saved $k: $(state_issue_get volk Issue-1 "$k")" "saved $k: $(_value "$k")"
    _eq "new issue $k: $(state_issue_get volk Issue-2 "$k")" "new issue $k: $(_state_issue_default "$k")"
  done

  state_resume_promote_restore volk Issue-1 "$DEVDOC/Issue-1"
  for k in $STATE_ISSUE_KEYS; do
    _eq "restored $k: $(state_issue_get volk Issue-1 "$k")" "restored $k: $(_value "$k")"
  done

  state_cleanup_finish volk
  for k in $STATE_ISSUE_KEYS; do
    case "$k" in last_step|last_step_name) continue ;; esac      # cleanup stamps these two
    _eq "reset $k: $(state_get volk "$k" || true)" "reset $k: $(_state_issue_default "$k")"
  done
}
