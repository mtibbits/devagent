# tests/lib/file-gate-fixture.bash — what a capture needs to pass the leak gate
# that scripts/capture/file.sh runs (#968). For every suite that files a capture.
#
#   fg_setup               isolate the home and write the fixture denylist; call it
#                          after the suite has made its own home
#   fg_config              (re)add the gate's two config keys; the last call of any
#                          helper that writes the config whole
#   fg_project <name>      a configured project that owns no devdoc of the test
#   fg_stamp <slug> [<devdoc> [<blocking>]]
#                          redteam.md, stamped by the real stamp-review.sh
#   fg_deps <slug> [<devdoc> [<value>]]
#                          fill the Blocked by: placeholder of a draft written from
#                          a template (#1105); before fg_stamp, which hashes the draft
#   fg_ready <project> <backend> <repo>
#                          the real gate's tracker and names checks pass here
#   fg_held                the leak-held exit code, from the registry
#   fg_clean [<capture dir>]
#                          no private name on the last run's output, in the
#                          capture (its draft.md aside) or in the state directory
#
# Every private name here is synthesised and starts `zzq`, as in
# tests/lib/post-gate-fixture.bash.

# The globals set here are read by the suites that load this file, and output /
# stderr are bats' own.
# shellcheck shell=bash disable=SC2034,SC2154

# shellcheck source=tests/lib/hermetic-env.bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322)

FG_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FG_CANARY=zzqcanary       # the one entry of the list at the default path
FG_SENTINEL=zzqsentinel   # the one entry of the fixture list
# The home the suite was started with, read at load, before any setup.
_FG_REAL_HOME="$HOME"

# The owners of the suites' mock trackers. Listed, the tracker check answers
# with no backend call, so a "nothing was called" assertion still holds.
FG_OWNERS=(github:fakeorg github:me github:o github:acme github:other github:scratch gitlab:grp jira:ABC)

_fg_da() { printf '%s\n' "${DA_HOME:-$HOME/.claude/devagent}"; }

fg_setup() {
  [ "$HOME" != "$_FG_REAL_HOME" ] || export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/.config" "$(_fg_da)/state" "$BATS_TEST_TMPDIR/fg"
  printf '%s\n' "$FG_CANARY" > "$HOME/.config/denylist.txt"
  FG_LIST="$BATS_TEST_TMPDIR/fg/denylist.txt"
  printf '%s\n' '# the fixture denylist' "$FG_SENTINEL" > "$FG_LIST"
  fg_config
}

# fg_config: both keys go above the config's first table header, so its own
# top-level keys stay top-level. It writes no comment: _toml.py refuses to edit
# a file that holds one. A config that has the keys already is left as it is.
fg_config() {
  local cfg owners
  cfg="$(_fg_da)/config.toml"
  [ -e "$cfg" ] || : > "$cfg"
  if grep -q '^auto_post_owners = ' "$cfg"; then return 0; fi
  if grep -q '^\[paths\]' "$cfg"; then echo "fg_config: $cfg has its own [paths] table" >&2; return 1; fi
  owners="$(printf '"%s", ' "${FG_OWNERS[@]}")"
  awk -v owners="[${owners%, }]" -v list="$FG_LIST" '
    function ours() {
      printf "auto_post_owners = %s\n\n[paths]\ndenylist_path = \"%s\"\n\n", owners, list
      done = 1
    }
    /^\[/ && !done { ours() }
    { print }
    END { if (!done) ours() }
  ' "$cfg" > "$cfg.fg" && mv "$cfg.fg" "$cfg"
}

fg_project() {
  local cfg
  cfg="$(_fg_da)/config.toml"
  if grep -qxF "[project.$1]" "$cfg"; then return 0; fi
  mkdir -p "$BATS_TEST_TMPDIR/fg/$1-src" "$BATS_TEST_TMPDIR/fg/$1-devdoc"
  printf '%s\n' '' "[project.$1]" "source_dir = \"$BATS_TEST_TMPDIR/fg/$1-src\"" \
    "devdoc_dir = \"$BATS_TEST_TMPDIR/fg/$1-devdoc\"" >> "$cfg"
}

fg_stamp() {
  local cap="${2:-${DEVAGENT_DEVDOC_DIR:-}}/Captures/$1" stamp="$FG_ROOT/scripts/capture/stamp-review.sh"
  rm -rf "$cap/redteam.md"   # --end refuses a record that --begin already found
  bash "$stamp" --begin "$cap/draft.md" > /dev/null || return 1
  printf '%s\n' "# Red-team — $1" '' 'Run: 2026-12-24 10:00' '' "### Blocking (${3:-0})" '' \
    '### Recommended (0)' '' '### Nits (0)' '' 'Verdict: ship' > "$cap/redteam.md"
  bash "$stamp" --end "$cap/draft.md" > /dev/null
}

fg_deps() {
  local draft="${2:-${DEVAGENT_DEVDOC_DIR:-}}/Captures/$1/draft.md" value="${3:-none}"
  grep -q '^Blocked by: <none, or a list' "$draft" || { echo "fg_deps: no placeholder in $draft" >&2; return 1; }
  awk -v value="$value" '/^Blocked by: <none, or a list/ { print "Blocked by: " value; next } { print }' "$draft" > "$draft.new" \
    && mv "$draft.new" "$draft"
}

# The text holds the canary, so a run that fell back to the default list holds.
# --backend-script names no file: a listed owner is never looked up.
fg_ready() {
  local text="$BATS_TEST_TMPDIR/fg/ready.md" c err rc
  printf '%s\n' "$FG_CANARY marker" > "$text"
  for c in tracker names; do
    rc=0
    err="$(bash "$FG_ROOT/scripts/lib/post-gate.sh" check "$c" --project "$1" --capture fg-ready --file "$text" \
      --repo "$3" --backend "$2" --backend-script "$BATS_TEST_TMPDIR/fg/none.sh" --no-record 2>&1)" || rc=$?
    if [ "$rc" -ne 0 ] || [ "$err" != "post-gate: $c pass" ]; then
      echo "fg_ready $*: $c: rc=$rc: $err" >&2
      return 1
    fi
  done
}

fg_held() { ( . "$FG_ROOT/scripts/lib/refusals.sh"; trust_exit_code leak-held ); }

fg_clean() {
  local cap="${1:-${DEVAGENT_DEVDOC_DIR:-}/Captures}" hits
  if grep -qi zzq <<<"${output:-}${stderr:-}"; then echo "fg_clean: a private name was printed" >&2; return 1; fi
  hits="$(grep -rliI zzq "$cap" "$(_fg_da)/state" | grep -v '/draft\.md$' || true)"
  [ -z "$hits" ] || { echo "fg_clean: a private name was written: $hits" >&2; return 1; }
}
