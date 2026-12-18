#!/usr/bin/env bats
# tests/review-wave.bats — #669: scripts/review-wave.sh. Part A: `range`, the
# diff range step 15's full run reviews: what came after implement's saved
# whole-branch review, or the whole branch when that review is missing or
# unusable. The source directory is a git repository; the implement review is
# a file in the issue's analysis directory, as implement.md writes it.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

RW="$PLUGIN_ROOT/scripts/review-wave.sh"

setup() {
  setup_tmp_devagent_home
  _toy
  unset DEVAGENT_UNATTENDED
  _ckw
  export DEVAGENT_DATE_OVERRIDE=2026-12-17
  TODAY="$DEVAGENT_DATE_OVERRIDE"
  mkdir -p "$D/analysis"
  _repo "$SRC"
  BASE="$(_head)"
  _tset baseline_sha "\"$BASE\""
}
teardown() { teardown_tmp_devagent_home; }

# _git <dir> <args>: git with a fixed identity.
_git() { local d="$1"; shift; git -C "$d" -c user.email=t@example.invalid -c user.name=t "$@"; }
_head() { _git "${1:-$SRC}" rev-parse HEAD; }

# _repo <dir> [<git init args>...]: a repository with one signed-off commit.
_repo() {
  local d="$1"; shift
  mkdir -p "$d"
  _git "$d" init -q "$@"
  printf 'one\n' > "$d/f.sh"
  _git "$d" add f.sh
  _git "$d" commit -q -s -m base
}

# _fix <text>: a new signed-off commit.
_fix() { printf '%s\n' "$1" >> "$SRC/f.sh"; _git "$SRC" commit -q -s -am "fix: $1"; }

# _ckw: Issue-7's checklist, rows 9 to 16, implement done, review in progress.
_ckw() {
  cat > "$CK" <<'EOF'
- [x]  9. implement
- [x] 14. draftmr
- [~] 15. review
- [ ] 16. redmr
- [ ] 17. preship

## Log
EOF
}

# _irev <file> <ctx> <range line|-> [<extra line>...]: an implement review as
# implement.md saves it: context, model, range, then a body that passes
# dispatch-lint --class review --kind full. `-` leaves out the range line.
_irev() {
  local f="$1" ctx="$2" rl="$3"; shift 3
  { printf 'context: %s\nmodel: opus (whole-branch review)\n' "$ctx"
    if [ "$rl" != - ]; then printf '%s\n' "$rl"; fi
    printf '\n# Code review\n\n## Summary\n1 blocking, 1 important, 0 minor\n\n'
    printf '### Critical\n- blocker 1: f.sh:1 breaks\n\n### Important\n- concern 1: f.sh:1 misleads\n'
    if [ "$#" -gt 0 ]; then printf '%s\n' "$@"; fi; } > "$f"
}

# _ir <reviewed> [<ctx>]: today's implement review of <base>..<reviewed>.
_ir() { _irev "$D/analysis/$TODAY-implement-review.md" "${2:-subagent}" "range: $BASE..$1 (whole branch)"; }

_rw() { run --separate-stderr "$RW" toy Issue-7 "$@"; }

# _ok <stdout>: the last run exited 0 and printed exactly <stdout>.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
_ok() {
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "$1" ] || { printf 'want: %s\ngot:  %s\n' "$1" "$output" >&2; return 1; }
}

# _whole <reason>: the whole-branch answer with <reason>.
_whole() { _ok "range: $BASE..$(_head) (whole branch: $1)"; }

@test "range: no implement review answers the whole branch" {
  _fix two
  _rw range
  _whole 'no implement review'
}

@test "range: an implement review at an ancestor answers since implement review" {
  _fix two
  local rev; rev="$(_head)"
  _ir "$rev"
  _fix three
  _rw range
  _ok "range: $rev..$(_head) (since implement review)"
}

@test "range: an implement review at HEAD answers an empty range since it" {
  _fix two
  _ir "$(_head)"
  _rw range
  _ok "range: $(_head)..$(_head) (since implement review)"
}

@test "range: a sha256 repository answers 64-hex heads" {
  rm -rf "$SRC"
  _repo "$SRC" --object-format=sha256
  BASE="$(_head)"
  _tset baseline_sha "\"$BASE\""
  [ "${#BASE}" -eq 64 ]
  _fix two
  local rev; rev="$(_head)"
  _ir "$rev"
  _fix three
  _rw range
  _ok "range: $rev..$(_head) (since implement review)"
}

@test "range: an inline implement review answers the whole branch and stays" {
  _fix two
  _ir "$(_head)" inline
  _rw range
  _whole 'implement review was inline'
  [ -f "$D/analysis/$TODAY-implement-review.md" ]
}

@test "range: an implement review dispatch-lint rejects answers the whole branch" {
  _fix two
  printf 'context: subagent\nmodel: opus\nrange: %s..%s (whole branch)\n\n# Code review\n\nno count line\n' \
    "$BASE" "$(_head)" > "$D/analysis/$TODAY-implement-review.md"
  _rw range
  _whole 'implement review rejected by dispatch-lint'
}

@test "range: an implement review with no range line answers the whole branch" {
  _fix two
  _irev "$D/analysis/$TODAY-implement-review.md" subagent -
  _rw range
  _whole 'implement review has no range line'
}

@test "range: an implement review that does not start at baseline_sha answers the whole branch" {
  _fix two
  local mid; mid="$(_head)"
  _fix three
  _irev "$D/analysis/$TODAY-implement-review.md" subagent "range: $mid..$(_head) (whole branch)"
  _fix four
  _rw range
  _whole 'implement review does not start at baseline_sha'
}

@test "range: a reviewed head that is not an ancestor of HEAD answers the whole branch" {
  _fix two
  _fix three
  _ir "$(_head)"
  _git "$SRC" reset -q --hard HEAD~1
  _fix other
  _rw range
  _whole 'reviewed head is not an ancestor of HEAD'
}

@test "range: an appended ## Rulings section still answers since implement review" {
  _fix two
  local rev; rev="$(_head)"
  _irev "$D/analysis/$TODAY-implement-review.md" subagent "range: $BASE..$rev (whole branch)" \
    '' '## Rulings' '- concern 1: not fixed, the text is right as it stands'
  _fix three
  _rw range
  _ok "range: $rev..$(_head) (since implement review)"
}

@test "range: the newest canonical name wins; other names are ignored" {
  _fix two
  local old; old="$(_head)"
  _irev "$D/analysis/2026-12-01-implement-review.md" subagent "range: $BASE..$old (whole branch)"
  _fix three
  local new; new="$(_head)"
  _irev "$D/analysis/2026-12-02-implement-review.md" subagent "range: $BASE..$new (whole branch)"
  _fix four
  _rw range
  _ok "range: $new..$(_head) (since implement review)"
}

@test "range: non-canonical implement review names are ignored" {
  _fix two
  local n
  for n in 2026-01-01-t3-implement-review.md implement-review.md 2026-01-01-implement-review-notes.md; do
    _irev "$D/analysis/$n" subagent "range: $BASE..$(_head) (whole branch)"
  done
  _rw range
  _whole 'no implement review'
}

@test "range: no baseline_sha is cannot tell, rc 1, nothing on stdout" {
  _tunset baseline_sha
  _rw range
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == 'review-wave.sh: cannot tell: '* ]]
}

@test "range: a tree with no HEAD commit is cannot tell, rc 1" {
  rm -rf "$SRC"
  mkdir -p "$SRC"
  _git "$SRC" init -q
  _rw range
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == 'review-wave.sh: cannot tell: '* ]]
}

@test "range: a well-formed id with no issue directory could not run, rc 1" {
  run --separate-stderr "$RW" toy Issue-99 range
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == 'review-wave: COULD NOT RUN — '* ]]
  rm "$CK"
  _rw range
  [ "$status" -eq 1 ]
  [[ "$stderr" == 'review-wave: COULD NOT RUN — '* ]]
}

@test "review-wave: usage errors refuse with rc 2 and write nothing" {
  local before; before="$(_snap)"
  local -a c
  for c in '' 'toy' 'toy Issue-7' 'toy Issue-7 range extra' 'toy Issue-7 nosuch' \
           'toy Issue-7 range --skip' 'toy Issue-7 --skip range' 'toy Issue-7 range --other' 'toy 7 range'; do
    # shellcheck disable=SC2086  # word-split on purpose
    run --separate-stderr "$RW" $c
    [ "$status" -eq 2 ] || { echo "argv=[$c] rc=$status err=$stderr" >&2; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == 'review-wave.sh: refused ('*'): '* ]] || { echo "argv=[$c] err=$stderr" >&2; return 1; }
  done
  run --separate-stderr "$RW" toy 7 range
  [[ "$stderr" == 'review-wave.sh: refused (bad-issue): '* ]]
  [ "$(_snap)" = "$before" ]
}

@test "range: writes nothing: tree, index and issue directory unchanged" {
  _fix two
  _ir "$(_head)"
  _fix three
  local before st ix
  before="$(_snap)"
  st="$(_git "$SRC" status --porcelain=v2 --branch)"
  ix="$(sha256sum < "$SRC/.git/index")"
  _rw range
  [ "$status" -eq 0 ]
  [ "$(_snap)" = "$before" ]
  [ "$(_git "$SRC" status --porcelain=v2 --branch)" = "$st" ]
  [ "$(sha256sum < "$SRC/.git/index")" = "$ix" ]
}

@test "preship-preflight reports leaves the implement review out of the chain" {
  _fix two
  _ir "$(_head)"
  printf 'context: subagent\nmodel: fable\n\n# Code review\n\n## Summary\n0 blocking\n' > "$D/analysis/$TODAY-review-run1.md"
  run --separate-stderr "$PLUGIN_ROOT/scripts/preship-preflight.sh" reports toy Issue-7 "$D"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$output" == *"$TODAY-review-run1.md"* ]]
  [[ "$output" != *implement-review* ]]
}
