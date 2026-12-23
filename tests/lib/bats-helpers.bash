# tests/lib/bats-helpers.bash
# Sourced by every .bats test via `load 'lib/bats-helpers'`.

PLUGIN_ROOT="${PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
export PLUGIN_ROOT
# #322: hermetic env (pins / git config / TZ / locale)
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"

setup_tmp_devagent_home() {
  DA_HOME="$(mktemp -d)"
  export DA_HOME
  mkdir -p "$DA_HOME/state" "$DA_HOME/secrets"
  chmod 700 "$DA_HOME/secrets"
}

teardown_tmp_devagent_home() {
  # #106 (F10): mktemp -d honors $TMPDIR, so on macOS / sandboxed TMPDIR the temp
  # home is not under /tmp and would leak. Accept ${TMPDIR:-/tmp} too (normalized).
  local tmp="${TMPDIR:-/tmp}" rc=0; tmp="${tmp%/}"
  if [[ -n "${DA_HOME:-}" && -d "$DA_HOME" \
        && ( "$DA_HOME" == /tmp/* || "$DA_HOME" == "$tmp"/* ) ]]; then
    rm -rf "$DA_HOME" || rc=$?
  fi
  # #1275: then release a passing test's scratch, unless the home's removal failed.
  [ "$rc" -ne 0 ] || release_test_scratch
  return "$rc"
}

# #1275: bats removes test scratch only when the whole run exits, so a
# `bats --jobs N` run held every test's $BATS_TEST_TMPDIR (about 0.8 GB) to the
# end. Release the dir of a test whose body passed (a skipped test's too) as its
# teardown ends; kept when the body failed or under --no-tempdir-cleanup. A
# teardown statement failing after this call fails a test whose dir is gone.
# Kept, too, when PATH reaches into it: bash may have hashed a command there that
# bats itself runs after teardown (doctor-harness's shadow dirs hold an rm).
# Never fails a teardown, so a release that stops working is silent: only the nested
# real-bats case in lib_bats_helpers.bats would show it. The cd (the subshell's own cwd
# stays out of the dir) and the empty, missing and `..` checks are belt and braces.
release_test_scratch() {
  [ "${BATS_TEST_COMPLETED:-}" = 1 ] || return 0
  [ -n "${BATS_TEMPDIR_CLEANUP:-}" ] || return 0
  local run="${BATS_RUN_TMPDIR:-}" d="${BATS_TEST_TMPDIR:-}"
  [ -n "$run" ] && [ -d "$d" ] || return 0
  case "$d" in "$run"/test/*/*|*/../*|*/..) return 0 ;; "$run"/test/?*) ;; *) return 0 ;; esac
  case ":$PATH:" in *":$d:"*|*":$d/"*) return 0 ;; esac
  ( cd "$run" && exec rm -rf -- "$d" ) 2>/dev/null || true
}

fixtures_dir() {
  echo "$PLUGIN_ROOT/tests/fixtures"
}

assert_file_mode() {
  local path="$1" want="$2"
  local got
  got="$(stat -c '%a' "$path")"
  [[ "$got" == "$want" ]] || {
    echo "expected mode $want on $path, got $got" >&2
    return 1
  }
}

install_fixture_config() {
  local fixture="$1"
  cp "$(fixtures_dir)/$fixture" "$DA_HOME/config.toml"
}

# skill_frontmatter <file> — echo a markdown file's YAML frontmatter (the block
# between the leading `---` markers). The extractor idiom was independently
# copied into tests/lib/skill-fixture-check.sh and tests/skill-next-size-canary.bats
# before this existed; new callers should use this.
skill_frontmatter() {
    awk '/^---$/{c++; next} c==1{print} c==2{exit}' "$1"
}

# #989: a checklist's row numbers in file order, space-joined.
checklist_row_nums() {
  grep -E '^- \[.\] +[0-9]+\.' "$1" | sed -E 's/^- \[.\] +([0-9]+)\..*/\1/' | tr '\n' ' ' | sed 's/ $//'
}

# "N name" for every row of the shipped standard checklist template — the
# canonical step list, shared rather than minted per suite.
canonical_steps() {
    sed -nE 's/^- \[.\][[:space:]]+([0-9]+)\.[[:space:]]+([a-z]+).*$/\1 \2/p' \
        "$PLUGIN_ROOT/templates/checklist-standard.md"
}

# state_canon <file> — #1155: a state file as sorted JSON, minus [pulled] and
# updated_at, so a test can show that a write changed nothing else.
state_canon() {
  python3 -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pathlib import Path
from _toml import _load
d = _load(Path(sys.argv[2]))
d.pop("pulled", None); d.pop("updated_at", None)
print(json.dumps(d, sort_keys=True, default=str))' "$PLUGIN_ROOT/scripts/lib" "$1"
}
