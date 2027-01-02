#!/usr/bin/env bats
# #713 task 6: every entry point calls trust_entry_check (or
# trust_entry_check_devdoc) once, and under an in-scope policy refuses before
# any backend call, devdoc write or state write. The census case holds
# TRUST_ENTRY_POINTS equal to the scripts that carry the column-0 call; the
# refusal case runs each real script against the gh-stub with whoami
# answering github:1001, an id the policy lists as a trusted approver.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'helpers/common'
load 'lib/trust-fixture'

SCOPE='scopes = ["github:github.com/acme/widgets"]'
# the gh-stub logs each call's argv, then its GH_HOST
WHOAMI_RE='^\[api\] \[-i\] \[--hostname\] \[github\.com\] \[user\]( GH_HOST=.*)?$'

setup() {
  trust_fixture_home
  unset GH_HOST DEVAGENT_ACTIVE_ISSUE DEVAGENT_ACTIVE_PROJECT DEVAGENT_PROJECT
  POL="$HOME/.config/devagent/trust"
}

teardown() {
  teardown_tmp_devagent_home
  devagent_test_teardown
}

# _wid: project `wid` (origin acme/widgets) with transition_issue = true, the
# gh-stub on PATH (whoami = github:1001), an active Issue-7 with a checklist
# and a STUCK file, a parked Issue-8, and a capture draft under the devdoc.
_wid() {
  setup_tmp_devagent_home
  STUB_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB_BIN"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$STUB_BIN/gh"
  chmod +x "$STUB_BIN/gh"
  export PATH="$STUB_BIN:$PATH"
  export GH_STUB_CASE=standard GH_STUB_ARGV_LOG="$BATS_TEST_TMPDIR/argv"
  export GH_STUB_EVENTS_DIR="$BATS_TEST_TMPDIR/ev"
  mkdir -p "$GH_STUB_EVENTS_DIR"
  echo '{"login":"worker","id":1001,"type":"User"}' > "$GH_STUB_EVENTS_DIR/user.json"
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/wid"
  mkdir -p "$DEVDOC/Issue-7" "$DEVDOC/Issue-8" "$DEVDOC/Captures/idea" "$BATS_TEST_TMPDIR/wid"
  cat > "$DA_HOME/config.toml" <<EOF
[project.wid]
source_dir = "$BATS_TEST_TMPDIR/wid"
devdoc_dir = "$DEVDOC"

[project.wid.permissions]
transition_issue = true

[project.wid.issue_source]
backend = "github"
repo = "acme/widgets"
dir_prefix = "Issue-"
EOF
  cat > "$DA_HOME/state/wid.toml" <<EOF
active_issue = "Issue-7"
issue_dir = "$DEVDOC/Issue-7"
mr_url = "https://github.com/acme/widgets/pull/9"
branch = "feat/7-widgets"

[parked]
Issue-8 = true
EOF
  local i
  for i in 7 8; do
    cat > "$DEVDOC/Issue-$i/checklist.md" <<EOF
# Checklist — Issue-$i

Template: standard

## Revision 1

- [x] 0. pull
- [x] 1. research
- [!] 2. draft
- [ ] 3. spike
- [ ] 8. branch
- [ ] 12. commit
- [ ] 18. ship
- [ ] 19. mergetoall
- [ ] 20. mergemr
- [ ] 24. cleanup

## Log
EOF
  done
  printf 'Step:        2 draft\nReason:      fixture\n' > "$DEVDOC/Issue-7/STUCK"
  printf '# A captured idea\n\nBody.\n' > "$DEVDOC/Captures/idea/draft.md"
  trust_fixture_policy "$POL" "$SCOPE" 'worker_identities = ["github:2002"]' \
    'trusted_approvers = ["github:1001"]'
}

# _snap: every path under the devdoc and the state dir, then each file's
# checksum — the "nothing was written" witness.
_snap() {
  find "$DEVDOC" "$DA_HOME/state" | sort
  find "$DEVDOC" "$DA_HOME/state" -type f -exec sha256sum {} + | sort
}

# _argv_for <entry-point>: the minimal arguments that carry <entry-point> to
# its trust check.
_argv_for() {
  case "$1" in
    pull)                        ARGS=(wid origin 7) ;;
    next|ship|cleanup|mergetoall|mergemr|comments|sync|transition-draft-start|park|unstuck|commit|branch|wbs-update|statusreport|doctor|quarantine-check|milestones|efficiency)
                                 ARGS=(wid) ;;
    capture/file)                ARGS=(--slug idea --target origin) ;;
    capture/crrf-run)            ARGS=(wid file --capture idea) ;;
    resume|switch)               ARGS=(wid Issue-8) ;;
    hold)                        ARGS=(wid Issue-7 --step draft --reason r --question-file "$BATS_TEST_TMPDIR/q.md") ;;
    answer)                      ARGS=(wid Issue-7 01 a) ;;
    redraft)                     ARGS=(wid Issue-7) ;;
    review-wave)                 ARGS=(wid Issue-7 mode) ;;
    depends)                     ARGS=(--project wid check Issue-7) ;;
    post)                        ARGS=(wid Issue-7 --kind comment --target acme/widget#5 --file x --review y) ;;
    devdoc-commit-target)        ARGS=(gate wid) ;;
    post-draft)                  ARGS=(wid Issue-7 --record post-draft-5) ;;
    answer-for-step)             ARGS=(wid --capture idea --acted 01) ;;
    stuck)                       ARGS=(wid "a reason") ;;
    revise)                      ARGS=(wid --no-chain) ;;
    spike)                       ARGS=(create wid) ;;
    curate-potholes)             ARGS=(start wid --layer project) ;;
    promote-potholes)            ARGS=(wid "$DEVDOC/Issue-7" --check) ;;
    wbs-init)                    ARGS=(wid --from-tracker --all) ;;
    wbs-estimate)                ARGS=(confirm wid Issue-7) ;;
    checklist-advance|migrate-checklist-numbering)
                                 ARGS=("$DEVDOC/Issue-7") ;;
    checklist-init)              ARGS=(--project wid "$DEVDOC/Issue-7") ;;
    checklist-log)               ARGS=("$DEVDOC/Issue-7" draft "a message") ;;
    checklist-mark)              ARGS=("$DEVDOC/Issue-7" 2 x) ;;
    checklist-round)             ARGS=("$DEVDOC/Issue-7" split record --tripped --subject aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa) ;;
    checklist-stuck)             ARGS=("$DEVDOC/Issue-7" "a reason") ;;
    checklist-unstuck)           ARGS=(--pending "$DEVDOC/Issue-7") ;;
    *) return 1 ;;
  esac
}

# _lib: source trust.sh as an entry point would.
_lib() {
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/trust.sh"
}

@test "entry-points: TRUST_ENTRY_POINTS equals the scripts calling trust_entry_check" {
  _lib
  local f found=() want missing extra
  while IFS= read -r f; do
    f="${f#"$PLUGIN_ROOT/scripts/"}"
    found+=("${f%.sh}")
  done < <(grep -rlE --include='*.sh' '^trust_(entry_check(_devdoc)?|doctor_block) "' "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/libexec" | sort)
  want="$(printf '%s\n' "${TRUST_ENTRY_POINTS[@]}" | sort)"
  missing="$(comm -23 <(printf '%s\n' "$want") <(printf '%s\n' "${found[@]}" | sort))"
  extra="$(comm -13 <(printf '%s\n' "$want") <(printf '%s\n' "${found[@]}" | sort))"
  [ -z "$missing" ] || { echo "in TRUST_ENTRY_POINTS but no call: $missing" >&2; return 1; }
  [ -z "$extra" ] || { echo "calls trust_entry_check but not in TRUST_ENTRY_POINTS: $extra" >&2; return 1; }
  [ "${#found[@]}" -ge 30 ] || { echo "only ${#found[@]} callers" >&2; return 1; }
}

# The list↔callers census cannot see a script in neither set; this one keys on
# the dispatch shapes themselves. init.sh is exempt: it runs before any
# project exists, so no scope can resolve.
@test "entry-points: every script that dispatches a backend or gh is an entry point" {
  _lib
  local f hits=() stray
  while IFS= read -r f; do
    f="${f#"$PLUGIN_ROOT/scripts/"}"
    hits+=("${f%.sh}")
  done < <(grep -lE 'BACKEND_DIR|scripts/issue|scripts/code|backend_sh|/\$backend\.sh|/\$\{backend\}\.sh|gh (api|pr|issue|auth)' \
             "$PLUGIN_ROOT"/scripts/*.sh "$PLUGIN_ROOT"/scripts/capture/*.sh "$PLUGIN_ROOT"/libexec/*.sh | sort)
  # positive control: the sweep sees known dispatchers.
  [[ " ${hits[*]} " == *" pull "* && " ${hits[*]} " == *" wbs-init "* ]] || { echo "sweep found: ${hits[*]}" >&2; return 1; }
  stray="$(comm -23 <(printf '%s\n' "${hits[@]}" | sort) <(printf '%s\n' "${TRUST_ENTRY_POINTS[@]}" init | sort))"
  [ -z "$stray" ] || { echo "dispatches but is not an entry point: $stray" >&2; return 1; }
}

# #932, the one exemption to "wrote nothing": in an unattended session
# (DEVAGENT_UNATTENDED set, CLAUDE_CODE_SESSION_ID a UUID) every script that
# sources scripts/lib/paths.sh moves $DA_HOME/state/watchdog/<session id>/script
# before it can refuse, so a refusal may leave that one empty file and nothing
# else. It is a progress mark for the launcher's watchdog, not issue state.
# `_refusals unattended` runs the matrix in such a session and allows exactly
# that path.
SID=0f8fad5b-d9cb-469f-a165-70867728950e

# _refusals [unattended]
_refusals() {
  local unattended="${1:-}" marked=0 tree
  local -a session=()
  [ -z "$unattended" ] || session=(env DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$SID")
  _wid
  _lib
  export DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_ISSUE_BACKEND_DIR="$PLUGIN_ROOT/scripts/issue"
  export DEVAGENT_REPO_ORIGIN=acme/widgets
  local ep before after fails=0 calls
  for ep in "${TRUST_ENTRY_POINTS[@]}"; do
    _argv_for "$ep" || { echo "no argv for $ep" >&2; fails=$((fails + 1)); continue; }
    rm -f "$GH_STUB_ARGV_LOG"
    rm -rf "$DA_HOME/state/watchdog"
    before="$(_snap)"
    run --separate-stderr "${session[@]}" "$PLUGIN_ROOT/scripts/$ep.sh" "${ARGS[@]}"
    if [ -n "$unattended" ]; then
      # The exemption, exactly: nothing, or the one empty file. Then it is
      # removed, so the snapshots compare everything else.
      tree="$(cd "$DA_HOME/state" && find watchdog 2>/dev/null | sort | xargs)"
      case "$tree" in
        "") ;;
        "watchdog watchdog/$SID watchdog/$SID/script")
          marked=$((marked + 1))
          [ ! -s "$DA_HOME/state/watchdog/$SID/script" ] || { echo "$ep: script is not empty" >&2; fails=$((fails + 1)); } ;;
        *) echo "$ep: left under state/watchdog: $tree" >&2; fails=$((fails + 1)) ;;
      esac
      rm -rf "$DA_HOME/state/watchdog"
    fi
    after="$(_snap)"
    if [ "$status" -ne 9 ] || [[ "$stderr" != *"trust: account github:1001 is in trusted_approvers"* ]]; then
      echo "$ep: rc=$status stderr=$stderr" >&2
      fails=$((fails + 1))
      continue
    fi
    calls=""
    [ ! -f "$GH_STUB_ARGV_LOG" ] || calls="$(grep -vE -- "$WHOAMI_RE" "$GH_STUB_ARGV_LOG" || true)"
    # doctor alone also asks `gh auth status` (its multi-account warning).
    [ "$ep" != doctor ] || calls="$(grep -vE '^\[auth\] \[status\] \[--hostname\] \[github\.com\]' <<<"$calls" || true)"
    if [ -n "$calls" ]; then
      echo "$ep: calls beyond whoami: $calls" >&2
      fails=$((fails + 1))
    fi
    if [ "$before" != "$after" ]; then
      echo "$ep: wrote before refusing:" >&2
      diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") >&2 || true
      fails=$((fails + 1))
    fi
  done
  # Every entry point sources paths.sh before its check, so each left the mark.
  if [ -n "$unattended" ] && [ "$marked" -ne "${#TRUST_ENTRY_POINTS[@]}" ]; then
    echo "only $marked of ${#TRUST_ENTRY_POINTS[@]} left the mark" >&2
    fails=$((fails + 1))
  fi
  [ "$fails" -eq 0 ]
}

@test "entry-points: each refuses with 9 when whoami is a trusted id" {
  _refusals
  [ ! -e "$DA_HOME/state/watchdog" ]
}

# #962: hold.sh reads the unattended marker to choose ask or hold, so this
# matrix is also its marker-set refusal; the one above is its ask-mode one.
@test "entry-points: the same refusals in an unattended session leave state/watchdog/<id>/script and nothing else (#932)" {
  _refusals unattended
}

@test "file: project derived from devdoc_dir; zero or two matches refuse 9" {
  _wid
  export DEVAGENT_ISSUE_BACKEND_DIR="$PLUGIN_ROOT/scripts/issue" DEVAGENT_REPO_ORIGIN=acme/widgets
  local f="$PLUGIN_ROOT/scripts/capture/file.sh"

  DEVAGENT_DEVDOC_DIR="$DEVDOC" run --separate-stderr "$f" --slug idea --target origin
  [ "$status" -eq 9 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [[ "$stderr" == *"trust: account github:1001 is in trusted_approvers"* ]]
  [ ! -e "$DEVDOC/Captures/idea/.pending" ]

  # No project owns this devdoc dir; an ambient DEVAGENT_PROJECT is never read.
  local other="$BATS_TEST_TMPDIR/devDoc/nobody"
  mkdir -p "$other/Captures/idea"
  cp "$DEVDOC/Captures/idea/draft.md" "$other/Captures/idea/"
  DEVAGENT_PROJECT=wid DEVAGENT_DEVDOC_DIR="$other" run --separate-stderr "$f" --slug idea --target origin
  [ "$status" -eq 9 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [[ "$stderr" == *"trust: capture/file could not resolve a project"* ]]

  # Two projects share wid's devdoc dir.
  cat >> "$DA_HOME/config.toml" <<EOF

[project.twin]
source_dir = "$BATS_TEST_TMPDIR/twin"
devdoc_dir = "$DEVDOC"
EOF
  rm -f "$GH_STUB_ARGV_LOG"
  DEVAGENT_DEVDOC_DIR="$DEVDOC" run --separate-stderr "$f" --slug idea --target origin
  [ "$status" -eq 9 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [[ "$stderr" == *"trust: capture/file could not resolve a project"* ]]
  [ ! -s "$GH_STUB_ARGV_LOG" ]
  [ ! -e "$DEVDOC/Captures/idea/.pending" ]
}

@test "entry-points: no gate is read before the entry check" {
  # A gate read before trust_entry_check sees config, not the policy (the
  # mergemr fail-open the #713 review found): in every entry point the column-0
  # check comes before the first permission_value / permission_gate call.
  local f check gate bad=""
  for f in $(grep -rlE --include='*.sh' '^trust_(entry_check(_devdoc)?|doctor_block) "' "$PLUGIN_ROOT/scripts"); do
    check="$(grep -nE '^trust_(entry_check(_devdoc)?|doctor_block) "' "$f" | head -n 1 | cut -d: -f1)"
    gate="$(grep -nE '(permission_value|permission_gate) "' "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | head -n 1 | cut -d: -f1)"
    if [ -n "$gate" ] && [ "$gate" -lt "$check" ]; then bad+=" ${f#"$PLUGIN_ROOT"/}:$gate<$check"; fi
  done
  [ -z "$bad" ] || { echo "gate read before the check:$bad" >&2; false; }
}

# ---- #965: the capture forms of the operator question ------------------------

# _capture_question: a valid question file at $BATS_TEST_TMPDIR/q.md, and CQ,
# the arguments that ask the capture `idea` of _wid a question at crrf.
_capture_question() {
  cat > "$BATS_TEST_TMPDIR/q.md" <<'Q'
## Question

File the draft as it is?

## Impediment

crrf: findings remain after round 3.

## Options

- `a` (recommended) File it.
- `b` Drop it.

## Evidence

Captures/idea/redteam.md
Q
  CQ=(wid --capture idea --step crrf --run r3 --reason r --question-file "$BATS_TEST_TMPDIR/q.md")
}

@test "capture: hold.sh --capture and answer.sh --capture exit 9 under a policy that refuses the worker and write nothing" {
  _wid
  _capture_question
  local before m n=0
  before="$(_snap)"
  for m in "" 1; do
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$PLUGIN_ROOT/scripts/hold.sh" "${CQ[@]}"
    [ "$status" -eq 9 ] || { echo "marker=$m rc=$status stderr=$stderr" >&2; return 1; }
    [[ "$stderr" == *"trust: account github:1001 is in trusted_approvers"* ]]
    [ "$(_snap)" = "$before" ]
    # The answer's capture form: the entry check comes first, so the marker
    # (its own `unattended` refusal) changes nothing.
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$PLUGIN_ROOT/scripts/answer.sh" wid --capture idea 01 a
    [ "$status" -eq 9 ] || { echo "answer marker=$m rc=$status stderr=$stderr" >&2; return 1; }
    [[ "$stderr" == *"trust: account github:1001 is in trusted_approvers"* ]]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

@test "capture: under a policy that covers the project both run" {
  _wid
  trust_fixture_policy "$POL" "$SCOPE" 'worker_identities = ["github:1001"]'
  _capture_question
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$PLUGIN_ROOT/scripts/hold.sh" "${CQ[@]}"
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$output" = "$DEVDOC/Captures/idea/STUCK" ]
  [ "$(head -1 "$DEVDOC/Captures/idea/STUCK")" = "Kind:        question" ]
  run --separate-stderr env -u DEVAGENT_UNATTENDED "$PLUGIN_ROOT/scripts/answer.sh" wid --capture idea 01 a
  [ "$status" -eq 0 ] || { echo "answer rc=$status stderr=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $DEVDOC/Captures/idea/questions/01-crrf.md" ]
  [ ! -e "$DEVDOC/Captures/idea/STUCK" ]
  [ -f "$DEVDOC/Captures/idea/questions/01-crrf.md" ]
}

# ---- #965: the door, scripts/answer-for-step.sh ------------------------------
# Its read forms make no entry check; `--capture <slug> --acted <NN>`, its one
# write, is the entry point (the matrix row above: exit 9, nothing written).

@test "door: the read forms answer under a policy that refuses the worker" {
  _wid
  local door="$PLUGIN_ROOT/scripts/answer-for-step.sh" rec="$DEVDOC/Captures/idea/questions/01-crrf.md"
  local tab=$'\t' before
  # A capture question answered under a policy that covers the project.
  trust_fixture_policy "$POL" "$SCOPE" 'worker_identities = ["github:1001"]'
  _capture_question
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$PLUGIN_ROOT/scripts/hold.sh" "${CQ[@]}"
  [ "$status" -eq 0 ] || { echo "hold rc=$status stderr=$stderr" >&2; return 1; }
  run --separate-stderr env -u DEVAGENT_UNATTENDED "$PLUGIN_ROOT/scripts/answer.sh" wid --capture idea 01 a
  [ "$status" -eq 0 ] || { echo "answer rc=$status stderr=$stderr" >&2; return 1; }
  [ -f "$rec" ]
  # The policy of the matrix: the account is a trusted approver, so every
  # entry point refuses it.
  trust_fixture_policy "$POL" "$SCOPE" 'worker_identities = ["github:2002"]' \
    'trusted_approvers = ["github:1001"]'
  run --separate-stderr "$PLUGIN_ROOT/scripts/checklist-log.sh" "$DEVDOC/Issue-7" draft "a message"
  [ "$status" -eq 9 ] || { echo "control rc=$status stderr=$stderr" >&2; return 1; }
  rm -f "$GH_STUB_ARGV_LOG"
  before="$(_snap)"
  # The issue form: draft has no answer.
  run --separate-stderr "$door" wid Issue-7 draft
  [ "$status" -eq 0 ] || { echo "issue form rc=$status stderr=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ -z "$stderr" ]
  # The capture read: the answer.
  run --separate-stderr "$door" wid --capture idea crrf
  [ "$status" -eq 0 ] || { echo "capture read rc=$status stderr=$stderr" >&2; return 1; }
  [ "$output" = "$rec${tab}a" ]
  [ -z "$stderr" ]
  # Neither asked who the account is, and neither wrote.
  [ ! -s "$GH_STUB_ARGV_LOG" ]
  [ "$(_snap)" = "$before" ]
  # --acted is refused: the record has no mark and is still the answer.
  run --separate-stderr "$door" wid --capture idea --acted 01
  [ "$status" -eq 9 ] || { echo "acted rc=$status stderr=$stderr" >&2; return 1; }
  [[ "$stderr" == *"trust: account github:1001 is in trusted_approvers"* ]]
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  # The check comes before the capture is resolved: a slug that names no
  # capture is refused by the policy, not as a usage error.
  run --separate-stderr "$door" wid --capture nope --acted 01
  [ "$status" -eq 9 ] || { echo "acted nope rc=$status stderr=$stderr" >&2; return 1; }
  [ "$(_snap)" = "$before" ]
  # Under the policy that covers the project the mark is written.
  trust_fixture_policy "$POL" "$SCOPE" 'worker_identities = ["github:1001"]'
  run --separate-stderr "$door" wid --capture idea --acted 01
  [ "$status" -eq 0 ] || { echo "acted rc=$status stderr=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(grep -c '^Acted:' "$rec")" -eq 1 ]
  run --separate-stderr "$door" wid --capture idea crrf
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
