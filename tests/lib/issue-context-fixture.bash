# tests/lib/issue-context-fixture.bash — #751: the setup and readers shared by
# tests/issue-context.bats and tests/issue-context-gitbash.bats. Load after
# lib/hold-fixture, whose toy project it builds on.
# shellcheck shell=bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

IC="$PLUGIN_ROOT/scripts/issue-context.sh"

setup() {
  setup_tmp_devagent_home
  _toy
  _ck x
}
teardown() { teardown_tmp_devagent_home; }

# _ck <glyph|none>: Issue-7's checklist, one revision block whose `branch` row
# carries that glyph; `none` leaves the row out.
_ck() {
  {
    printf '%s\n' '# Issue-7 — Workflow checklist' '' '## Revision 1' '' '- [x]  0. pull' '- [x]  2. draft'
    [ "$1" = none ] || printf -- '- [%s]  8. branch\n' "$1"
    printf '%s\n' '- [ ]  9. implement' '' '## Log'
  } > "$CK"
}

_git() { git -C "$1" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "${@:2}"; }

# _repo <dir>: a git repo there with one commit, C1.
# shellcheck disable=SC2034  # C1 is read by the loading files
_repo() {
  mkdir -p "$1"
  _git "$1" init -q
  printf 'a\n' > "$1/f"; _git "$1" add f; _git "$1" commit -q -m one
  C1="$(_git "$1" rev-parse HEAD)"
}

_ic() { run --separate-stderr "$IC" "$@"; }

# _val <key>: that key's value in the last run's output.
# shellcheck disable=SC2154  # $output is set by `run`
_val() { sed -n "s/^$1=//p" <<< "$output"; }

# _ok: the last run exited 0 and said nothing on stderr.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
_ok() { [[ "$status" -eq 0 && -z "$stderr" ]] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }; }
