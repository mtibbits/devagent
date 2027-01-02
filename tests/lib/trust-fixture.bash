# tests/lib/trust-fixture.bash — shared trust-policy fixtures (#713).
# Load after lib/bats-helpers.

. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322)

TRUST_PY="$PLUGIN_ROOT/scripts/lib/trust_policy.py"

# The smallest valid policy: one exact repo scope and one worker id.
TRUST_FIXTURE_MIN=(
  'scopes = ["github:github.com/acme/widgets"]'
  'worker_identities = ["github:1001"]'
)

# The approval every fixture policy carries unless it assigns its own (#716):
# the label a trusted approver applies, named by its tracker id.
TRUST_FIXTURE_APPROVAL='approval = { kind = "label", id = "LA_ready" }'

# The screen every fixture policy carries unless it assigns its own (#717):
# off, so no fixture pull reaches a screener CLI. A test about the screen
# assigns `screen_model` itself.
TRUST_FIXTURE_SCREEN='screen_model = "off"'

# The claim label every fixture policy carries unless it assigns its own
# (#719): a scope with no claim label refuses every pull.
TRUST_FIXTURE_CLAIM='claim = "devagent:claimed"'

# trust_fixture_policy <dir> [toml-lines…]: write <dir>/policy.toml from the
# given lines (TRUST_FIXTURE_MIN when none are given). TRUST_FIXTURE_APPROVAL
# is written as the first line, TRUST_FIXTURE_SCREEN as the next and
# TRUST_FIXTURE_CLAIM as the third (a later line may open a table), each
# unless a given line assigns that key itself, or TRUST_FIXTURE_NO_APPROVAL=1
# / TRUST_FIXTURE_NO_SCREEN=1 / TRUST_FIXTURE_NO_CLAIM=1. An argument may
# hold several lines (a sample read from a doc): every line is scanned.
trust_fixture_policy() {
  local dir="$1" skip=0 noscreen=0 noclaim=0
  shift
  [ $# -gt 0 ] || set -- "${TRUST_FIXTURE_MIN[@]}"
  mkdir -p "$dir"
  [ "${TRUST_FIXTURE_NO_APPROVAL:-}" != 1 ] || skip=1
  ! printf '%s\n' "$@" | grep -qE '^[[:space:]]*approval[[:space:]]*=' || skip=1
  [ "${TRUST_FIXTURE_NO_SCREEN:-}" != 1 ] || noscreen=1
  ! printf '%s\n' "$@" | grep -qE '^[[:space:]]*screen_model[[:space:]]*=' || noscreen=1
  [ "${TRUST_FIXTURE_NO_CLAIM:-}" != 1 ] || noclaim=1
  ! printf '%s\n' "$@" | grep -qE '^[[:space:]]*claim[[:space:]]*=' || noclaim=1
  {
    [ "$skip" = 1 ] || printf '%s\n' "$TRUST_FIXTURE_APPROVAL"
    [ "$noscreen" = 1 ] || printf '%s\n' "$TRUST_FIXTURE_SCREEN"
    [ "$noclaim" = 1 ] || printf '%s\n' "$TRUST_FIXTURE_CLAIM"
    printf '%s\n' "$@"
  } > "$dir/policy.toml"
}

# trust_fixture_history: the approved history a fixture issue starts from
# (#716), as two bc_rec lines: created by an outsider (3003), then the approval
# label of TRUST_FIXTURE_APPROVAL applied by approver 2002. The approval is
# dated after every fixture time, the `date -u`-relative ones included, so
# every edit, comment and release a test records precedes it.
trust_fixture_history() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
    2026-01-01T00:00:00Z '?' 3003 user created '' \
    2099-01-01T00:00:00Z 990001 2002 user labeled 'LA_ready ready'
}

# trust_fixture_home: point HOME at a fresh tmp dir, so the user-level policy
# location ($HOME/.config/devagent/trust) is the test's own.
trust_fixture_home() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
}

# trust_py <verb> [args…]: run trust_policy.py exactly as trust.sh does.
trust_py() {
  python3 -I -X utf8 "$TRUST_PY" "$@"
}

# The quarantine label line an in-scope success-path policy needs (#714: a
# scope with no quarantine label refuses, exit 9).
# shellcheck disable=SC2034  # read by trust-doctor.bats and trust-identity.bats
TRUST_FIXTURE_QUARANTINE='quarantine = "devagent:quarantine"'

# trust_fixture_quarantine_shim: a backend dir whose github.sh answers the
# #714 quarantine reads itself (events: trust_fixture_history, so no
# quarantine record; state-exists: the label is there) and the #953 reads
# (comment-records: none) and hands every other verb to the real backend, so a
# success-path test under a policy keeps its gh-stub argv log as it was.
# `events --kinds` goes to the real backend, which prints the GitHub table
# without calling gh. The history is the shim's own events.base.tsv, beside
# its github.sh; without that file `events` prints nothing. A `claim` write
# (#719) appends its record by ${QB_WHOAMI:-1001} to events.claim.tsv, which
# `events` prints next, and `on_draft_start` exits 0; neither calls gh.
trust_fixture_quarantine_shim() {
  local d="$BATS_TEST_TMPDIR/qshim"
  mkdir -p "$d"
  trust_fixture_history > "$d/events.base.tsv"
  # shellcheck disable=SC2016  # the shim's own lines, expanded when it runs
  printf '%s\n' '#!/usr/bin/env bash' \
    'base="${BASH_SOURCE[0]%/*}/events.base.tsv" claim="${BASH_SOURCE[0]%/*}/events.claim.tsv"' \
    'case "${1:-}" in' \
    '  events) [ "${2:-}" = --kinds ] || { [ ! -f "$base" ] || cat "$base"; [ ! -f "$claim" ] || cat "$claim"; exit 0; } ;;' \
    '  comment-records|state-exists) exit 0 ;;' \
    '  transition) case "${4:-}" in' \
    '    on_draft_start) exit 0 ;;' \
    '    claim) printf "%s\t%s\t%s\tuser\tlabeled\tLA_c devagent:claimed\n" 2026-11-02T10:00:00Z 1 "${QB_WHOAMI:-1001}" >> "$claim"; exit 0 ;;' \
    '  esac ;;' \
    'esac' \
    "exec \"$PLUGIN_ROOT/scripts/issue/github.sh\" \"\$@\"" > "$d/github.sh"
  chmod +x "$d/github.sh"
  export DEVAGENT_ISSUE_BACKEND_DIR="$d"
}
