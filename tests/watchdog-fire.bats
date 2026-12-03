#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/watchdog-fire.bats — #972: `watchdog.sh fire` records a launcher's kill
# of a stalled unattended session as a `Kind: watchdog` STUCK beside a `[!]` row
# and one `stuck` notification line. Tagged for the Git Bash job (#1097): the
# writer's rename, the transcript helper and fire's file and process handling
# must hold on Windows as on Linux.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'

setup() {
  setup_tmp_devagent_home
  local l
  for l in paths io config checklist; do
    # shellcheck source=/dev/null
    source "$PLUGIN_ROOT/scripts/lib/$l.sh"
  done
  D="$BATS_TEST_TMPDIR/devdoc/Issue-1"
  mkdir -p "$D"
}

teardown() { teardown_tmp_devagent_home; }

# ---- writer (Task 1): the Windows leg of stuck_write's atomic replace ----------

@test "writer: an atomic replace over an existing STUCK leaves the new bytes and no temp" {
  printf '%s\n' 'Step:        1 research' 'Reason:      old' > "$D/STUCK"
  printf '%s\n' 'Session:     abc' 'Leftovers:   none seen' > "$BATS_TEST_TMPDIR/b"
  run stuck_write "$D" 6 prune r '5 improve' watchdog "$BATS_TEST_TMPDIR/b"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  printf '%s\n' 'Kind:        watchdog' 'Step:        6 prune' 'Reason:      r' \
    'Last good:   5 improve' 'Created:     T' '' 'Session:     abc' 'Leftovers:   none seen' \
    > "$BATS_TEST_TMPDIR/want"
  sed -E 's/^(Created:     ).+$/\1T/' "$D/STUCK" | cmp "$BATS_TEST_TMPDIR/want" -
  [ -z "$(find "$D" -maxdepth 1 -name '.tmp.*')" ]
}
