# tests/lib/post-fixture.bash — #927: the shared fixture of tests/post.bats and
# tests/post-holds.bats. Load after lib/bats-helpers.
#
# post_setup runs the leak gate's fixture (pg_setup: its own DA_HOME and HOME,
# a fixture denylist, a canary at the default path, the gh-stub first on PATH)
# and gives project alpha an issue directory, Issue-7, with the rows the hold
# fixture's `_toy` writes and a `## Log`, and alpha's state file. DEVDOC and CK
# name alpha's devdoc and Issue-7's checklist, so the hold fixture's `_snap`,
# `_parks`, `_tree` and `_q` work on it. Neither shared fixture is edited here.
# Every private name is synthesised and starts `zzq` (post_clean).

# The globals set here are read by the suites that load this file.
# shellcheck shell=bash disable=SC2034,SC2154

# shellcheck source=tests/lib/hermetic-env.bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322)
# shellcheck source=tests/lib/post-gate-fixture.bash
. "$(dirname "${BASH_SOURCE[0]}")/post-gate-fixture.bash"
# shellcheck source=tests/lib/hold-fixture.bash
. "$(dirname "${BASH_SOURCE[0]}")/hold-fixture.bash"

POST_SH="$PLUGIN_ROOT/scripts/post.sh"
POST_TARGET='acme/widgets#7'
POST_URL='https://github.com/acme/widgets/issues/7#issuecomment-1'

# _post_issue: (re)write Issue-7's checklist, rows as `_toy`'s, and alpha's
# state file.
_post_issue() {
  mkdir -p "$D"
  cat > "$CK" <<'EOF'
- [x]  0. pull
- [x]  2. draft
- [x]  4. scope
- [~]  5. improve
- [ ]  6. prune
- [ ] 12. commit
- [ ] 24. cleanup

## Log
EOF
  cat > "$DA_HOME/state/alpha.toml" <<EOF
active_issue = "Issue-7"
issue_dir = "$D"
EOF
}

post_setup() {
  pg_setup
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/alpha"
  SRC="$BATS_TEST_TMPDIR/src/alpha"
  D="$DEVDOC/Issue-7"
  CK="$D/checklist.md"
  mkdir -p "$SRC"
  _post_issue
  unset DEVAGENT_UNATTENDED DEVAGENT_ISSUE_BACKEND_DIR DEVAGENT_ACTIVE_ISSUE DEVAGENT_ACTIVE_PROJECT
  # shellcheck disable=SC2119  # the fixture post and record, at their defaults
  pg_post
  # shellcheck disable=SC2119
  pg_record
}

# post_send: post.sh's send form for the fixture post, through pg_run (stdout
# and stderr apart; a gate line outside the contract or a sentinel on stderr
# fails the test). A prefix assignment varies POST_SH, POST_TARGET, POST or
# RECORD for one call.
post_send() {
  pg_run "$POST_SH" alpha Issue-7 --kind comment --target "$POST_TARGET" \
    --file "$POST" --review "$RECORD"
}

# post_edit_texts: an edit of a three-line issue body (#967): BASE is the body
# the edit was made from, which the gh-stub serves, and the fixture post is the
# new body, with its review record.
post_edit_texts() {
  BASE="$BATS_TEST_TMPDIR/base.md"
  printf '%s\n' "$PG_CANARY marker" 'The old line.' 'The last line.' > "$BASE"
  printf '%s\n' "$PG_CANARY marker" 'The new line.' 'The last line.' > "$POST"
  # shellcheck disable=SC2119
  pg_record
  pg_issue_body "$BASE"
}

# post_edit: post.sh's send form for that edit, through pg_run.
post_edit() {
  pg_run "$POST_SH" alpha Issue-7 --kind edit-body --base "$BASE" --target "$POST_TARGET" \
    --file "$POST" --review "$RECORD"
}

# _hit: a fixture post whose line 3 holds the fixture denylist's entry, and its
# record.
_hit() {
  printf '%s\n' "$PG_CANARY marker" '' "A note on $PG_SENTINEL here." > "$POST"
  # shellcheck disable=SC2119
  pg_record
}

# _events <event>: the notifications file's lines with that event.
_events() {
  python3 -c 'import json, sys
n = 0
try:
    for l in open(sys.argv[1], encoding="utf-8"):
        if l.strip() and json.loads(l).get("event") == sys.argv[2]:
            n += 1
except (FileNotFoundError, IsADirectoryError):
    pass
print(n)' "$PG_NOTIFY" "$1"
}

# post_state <NN> <Key> [<kind>]: a header value of post <NN>'s sidecar, or
# nothing. The kind is comment when not given.
post_state() { ( _lib; stuck_header_value "$D/posts/$1-${3:-comment}.state" "$2" ); }

# post_posts: the comment POSTs the gh-stub took (0 when none).
post_posts() {
  if [ -e "$GH_STUB_GATE_DIR/comment.posts" ]; then grep -c '' "$GH_STUB_GATE_DIR/comment.posts"; else printf '0\n'; fi
}

# post_answer <QQ> <id>: the operator's answer, interactive.
post_answer() {
  env -u DEVAGENT_UNATTENDED bash "$PLUGIN_ROOT/scripts/answer.sh" alpha Issue-7 "$1" "$2"
}

# post_reset: a fresh issue directory and stub state, for a loop's next leg.
post_reset() {
  rm -rf "$D"
  rm -f "$GH_STUB_GATE_DIR"/comment.* "$GH_STUB_GATE_DIR"/issue.* "$GH_STUB_ARGV_LOG" "$PG_NOTIFY"
  _post_issue
}

# post_clean: no `zzq` name in the checklist, the sidecars, STUCK, questions/,
# the notifications file, or the last run's stdout and stderr. A grep that
# could not run (status above 1) fails it. The staged posts/*.md copies are
# left out: they hold the text byte for byte.
post_clean() {
  local f rc
  local -a files=("$CK")
  for f in "$D"/posts/*.state "$D/STUCK" "$D"/questions/*.md "$PG_NOTIFY"; do
    [ ! -e "$f" ] || files+=("$f")
  done
  rc=0
  grep -qi zzq -- "${files[@]}" || rc=$?
  [ "$rc" -eq 1 ] || { echo "post_clean: zzq found or grep failed (rc $rc)" >&2; grep -il zzq -- "${files[@]}" >&2; return 1; }
  rc=0
  printf '%s\n%s\n' "${output:-}" "${stderr:-}" | grep -qi zzq || rc=$?
  [ "$rc" -eq 1 ] || { echo "post_clean: zzq in the output (rc $rc)" >&2; return 1; }
}
