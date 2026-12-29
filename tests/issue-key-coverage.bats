#!/usr/bin/env bats
# #1363: every per-issue key a script writes with state_ctx_set_many or
# state_issue_set_many must be in both STATE_ISSUE_KEYS (saved by park and pull) and
# _STATE_RESTORE_SPECS (restored by resume, reset by pull and cleanup). A key in neither
# is lost on a park and read by the next issue. tests/state.bats checks that the two
# lists agree; this file checks them against the writers, which
# tests/lib/issue-key-writes.py reads (its header states the limits).
# tests/issue-key-lifecycle.bats checks what the lists do.
load 'lib/bats-helpers'

setup() {
  setup_tmp_devagent_home
  local l
  for l in paths io config state; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
  PLANT="$BATS_TEST_TMPDIR/plant"
  mkdir -p "$PLANT/lib"
  # Git Bash gives Windows python3 the C:/ form, and the reader prints the path it was given.
  if command -v cygpath >/dev/null 2>&1; then PLANT="$(cygpath -m -- "$PLANT")"; fi
}

teardown() { teardown_tmp_devagent_home; }

# _writes [file...]: the reader over the given files, by default over every tracked
# file outside tests/ and the docs that names a writer or assigns PRESHIP_RECORD_KEYS.
_writes() {
  if [ $# -gt 0 ]; then
    python3 "$PLUGIN_ROOT/tests/lib/issue-key-writes.py" "$@"
    return
  fi
  ( cd "$PLUGIN_ROOT" || exit 1
    git ls-files -z -- ':!tests' ':!docs' ':!docs-site' ':!*.md' \
      | xargs -0 grep -lZE 'state_(ctx|issue)_set_many|PRESHIP_RECORD_KEYS\+?=' \
      | xargs -0 python3 tests/lib/issue-key-writes.py )
}

# _uncovered: of the `key` records on stdin, each key that either list lacks.
_uncovered() {
  local tag key site i specs=" "
  for ((i = 1; i < ${#_STATE_RESTORE_SPECS[@]}; i += 3)); do specs+="${_STATE_RESTORE_SPECS[i]} "; done
  while IFS=$'\t' read -r tag key site; do
    [ "$tag" = key ] || continue
    [[ " $STATE_ISSUE_KEYS " == *" $key "* && "$specs" == *" $key "* ]] || printf '%s\n' "$key"
  done | sort -u
}

# _eq <got> <want>
_eq() { [ "$1" = "$2" ] || { printf 'got:  [%s]\nwant: [%s]\n' "$1" "$2" >&2; return 1; }; }

# _reads <shape> (script on stdin): the planted script is read, and its zz_new reported.
_reads() {
  cat > "$PLANT/$1.sh"
  run _writes "$PLANT/$1.sh"
  [ "$status" -eq 0 ] || { printf '%s: %s\n' "$1" "$output" >&2; return 1; }
  _eq "$1: $(_uncovered <<<"$output")" "$1: zz_new"
}

# _refuses <reason> <path under the plant dir> (script on stdin): exit 1 with that reason,
# at the script's own path.
_refuses() {
  cat > "$PLANT/$2"
  run _writes "$PLANT/$2"
  [ "$status" -eq 1 ] || { printf '%s: exit %s: %s\n' "$2" "$status" "$output" >&2; return 1; }
  grep -F "unreadable"$'\t'"$PLANT/$2:" <<<"$output" | grep -qF -- "$1" \
    || { printf '%s: no "%s" in: %s\n' "$2" "$1" "$output" >&2; return 1; }
}

@test "#1363 every key a script writes per issue is in both state lists" {
  run _writes
  echo "$output" >&2
  [ "$status" -eq 0 ]
  # The reader saw the tree: a floor on the calls (25 when written), and one known key
  # for each way a script passes its keys.
  local calls
  calls="$(sed -n $'s/^calls\t//p' <<<"$output")"
  [ "$calls" -ge 20 ]
  grep -qE $'^key\tverified_head\tscripts/preship-verified-head.sh:' <<<"$output"      # literal
  grep -qE $'^key\tmr_url\tscripts/ship.sh:' <<<"$output"                              # continued line
  grep -qE $'^key\tpending_comments_file\tscripts/redraft.sh:' <<<"$output"            # array
  grep -qE $'^key\tpreship_verdict_tree\tscripts/revise.sh:' <<<"$output"              # array filled in a loop
  grep -qE $'^key\tbaseline_sha\tscripts/branch.sh:' <<<"$output"                      # "$@"
  _eq "not in both lists: $(_uncovered <<<"$output" | tr '\n' ' ')" "not in both lists: "
}

@test "#1363 the check fails when a key is missing from either list" {
  run _writes
  [ "$status" -eq 0 ]
  local writes="$output" keys="$STATE_ISSUE_KEYS" i
  _eq "$(_uncovered <<<"$writes" | grep -cx mr_url || true)" 0
  STATE_ISSUE_KEYS="${keys/ mr_url / }"
  _eq "$(_uncovered <<<"$writes" | grep -cx mr_url || true)" 1
  STATE_ISSUE_KEYS="$keys"
  _eq "$(_uncovered <<<"$writes" | grep -cx mr_url || true)" 0
  local -a kept=()
  for ((i = 0; i < ${#_STATE_RESTORE_SPECS[@]}; i += 3)); do
    [ "${_STATE_RESTORE_SPECS[i + 1]}" = mr_url ] || kept+=("${_STATE_RESTORE_SPECS[@]:i:3}")
  done
  _STATE_RESTORE_SPECS=("${kept[@]}")
  _eq "$(_uncovered <<<"$writes" | grep -cx mr_url || true)" 1
}

@test "#1363 the check reads a new key in every call shape" {
  _reads literal <<'SH'
state_ctx_set_many "$p" "$i" str zz_new "$v"
SH
  _reads issue-writer <<'SH'
state_issue_set_many "$p" "$i" int zz_new 1
SH
  _reads continued <<'SH'
state_ctx_set_many "$p" "$i" \
  str mr_url "$(printf '%s' ")" | tr -d "x")" \
  str zz_new "v"
SH
  _reads nested-quotes <<'SH'
state_ctx_set_many "$p" "$i" str branch "${x:-"$(f "a)" 'b"' "${y%)}")"}" str zz_new "v"
SH
  _reads appended-array <<'SH'
upd=()
[ -z "$x" ] || upd+=(str zz_new "$x")
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _reads forwarded <<'SH'
_finish() {
    local on="$1" text="$2"; shift 2
    state_ctx_set_many "$p" "$i" "$@" str last_step 1
}
_finish main "text" str zz_new "$x"
SH
  _reads loop-over-a-list <<'SH'
KEYS=(branch
  zz_new)
upd=()
for k in "${KEYS[@]}"; do upd+=(str "$k" ""); done
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _reads loop-over-words <<'SH'
for k in branch zz_new; do
  state_ctx_set_many "$p" "$i" str "$k" ""
done
SH
  _reads condition <<'SH'
if ( state_ctx_set_many "$p" "$i" str zz_new "$x" ); then :; fi
SH
  _reads after-or <<'SH'
[ -z "$x" ] || state_ctx_set_many "$p" "$i" str zz_new "$x" || true
SH
  _reads case-arm <<'SH'
case "$x" in
  a) state_ctx_set_many "$p" "$i" str zz_new "$x" ;;
esac
SH
  # A call in a comment is no call.
  printf '%s\n' '  # state_ctx_set_many "$p" "$i" str zz_new "$x"' > "$PLANT/comment.sh"
  run _writes "$PLANT/comment.sh"
  [ "$status" -eq 0 ]
  _eq "$output" $'calls\t0'
}

@test "#1363 the check does not see a write its header says it does not see" {
  # The stated limits, measured, so that the text stays true: a write that bypasses the
  # two functions, an array that another file changes, then a loop variable that a function
  # called in the loop changes.
  local line n=0
  while IFS= read -r line; do
    n=$((n + 1))
    printf '%s\n' "$line" > "$PLANT/bypass.sh"
    run _writes "$PLANT/bypass.sh"
    [ "$status" -eq 0 ]
    _eq "$line => $output" "$line => "$'calls\t0'
  done <<'SH'
state_set "$p" zz_new "$x"
state_set_many "$p" str zz_new "$x"
state_set_int "$p" zz_new 1
python3 "$lib/_toml.py" set "$f" zz_new "$x"
SH
  _eq "$n" 4
  printf '%s\n' '_add() { upd+=(str zz_new x); }' > "$PLANT/other.sh"
  printf '%s\n' 'upd=(str branch x)' _add 'state_ctx_set_many "$p" "$i" "${upd[@]}"' > "$PLANT/caller.sh"
  run _writes "$PLANT/caller.sh" "$PLANT/other.sh"
  [ "$status" -eq 0 ]
  _eq "$output" "$(printf 'key\tbranch\t%s:3\ncalls\t1' "$PLANT/caller.sh")"
  cat > "$PLANT/loop.sh" <<'SH'
_swap() { k=zz_new; }
for k in branch; do
  _swap
  state_ctx_set_many "$p" "$i" str "$k" ""
done
SH
  run _writes "$PLANT/loop.sh"
  [ "$status" -eq 0 ]
  _eq "$output" "$(printf 'key\tbranch\t%s:4\ncalls\t1' "$PLANT/loop.sh")"
}

@test "#1363 the check refuses a call it cannot read" {
  # Keys.
  _refuses 'the key "$k" is not the variable of a loop around it' key-variable.sh <<'SH'
state_ctx_set_many "$p" "$i" str "$k" "$x"
SH
  _refuses 'the key "$k" is not the variable of a loop around it' key-outside-its-loop.sh <<'SH'
for k in branch mr_url; do upd+=(str "$k" ""); done
_later() { local k="$1"; upd+=(str "$k" "$2"); }
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _refuses 'the loop over "$k" can change it' key-changed-in-its-loop.sh <<'SH'
for k in branch mr_url; do
  k="zz_new"
  state_ctx_set_many "$p" "$i" str "$k" ""
done
SH
  _refuses 'the key "zz_$k" is not a literal' key-built.sh <<'SH'
for k in a b; do state_ctx_set_many "$p" "$i" str "zz_$k" ""; done
SH
  _refuses 'no given file assigns the list KEYS' key-list-elsewhere.sh <<'SH'
for k in "${KEYS[@]}"; do state_ctx_set_many "$p" "$i" str "$k" ""; done
SH
  # Arrays.
  _refuses 'array upd is not assigned in this file' array-unassigned.sh <<'SH'
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _refuses 'array upd is used at' array-mapfile.sh <<'SH'
mapfile -t upd < "$f"
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _refuses 'array upd is used at' array-readarray.sh <<'SH'
upd=()
readarray -t upd < "$f"
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _refuses 'array upd is used at' array-read.sh <<'SH'
upd=()
read -ra upd <<<"$x"
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _refuses 'array upd is used at' array-nameref.sh <<'SH'
_fill() { local -n a="$1"; a+=(str zz_new x); }
upd=()
_fill upd
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _refuses 'array upd is used at' array-element.sh <<'SH'
upd=(str branch x)
upd[1]=zz_new
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _refuses 'array upd is expanded at' array-slice.sh <<'SH'
upd=(str branch x)
echo "${upd[1]:=zz_new}"
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  _refuses 'expected str, int or bool, got $(_more)' array-from-a-command.sh <<'SH'
upd=($(_more))
state_ctx_set_many "$p" "$i" "${upd[@]}"
SH
  # "$@".
  _refuses '"$@" outside a function' argv-top-level.sh <<'SH'
state_ctx_set_many "$p" "$i" "$@"
SH
  _refuses 'without exactly one shift, on its first line' argv-two-shifts.sh <<'SH'
_f() {
  local a="$1"; shift
  [ -z "$a" ] || shift
  state_ctx_set_many "$p" "$i" "$@"
}
_f a b str branch x
SH
  _refuses 'without exactly one shift, on its first line' argv-shift-in-a-branch.sh <<'SH'
_f() {
  if [ "$1" = -q ]; then :; shift; fi
  state_ctx_set_many "$p" "$i" "$@"
}
_f -q str branch x
SH
  _refuses 'runs set before it forwards "$@"' argv-reset.sh <<'SH'
_f() {
  shift
  set -- str zz_new x
  state_ctx_set_many "$p" "$i" "$@"
}
_f a str branch x
SH
  _refuses 'from a library' lib/argv.sh <<'SH'
_f() {
  shift
  state_ctx_set_many "$p" "$i" "$@"
}
_f a str branch x
SH
  _refuses '_f is never called in this file' argv-no-caller.sh <<'SH'
_f() {
  shift
  state_ctx_set_many "$p" "$i" "$@"
}
SH
  # Words that can split, or that are no triplet.
  _refuses 'expected str, int or bool, got $args' word-unquoted-args.sh <<'SH'
state_ctx_set_many "$p" "$i" $args
SH
  _refuses 'the value $x can be more than one word' word-unquoted-value.sh <<'SH'
state_ctx_set_many "$p" "$i" str branch $x
SH
  _refuses 'the leading argument $rest can be more than one word' word-unquoted-issue.sh <<'SH'
rest="Issue-1 str zz_new v"
state_ctx_set_many "$p" $rest str branch x
SH
  _refuses 'the leading argument "${target[@]}" can be more than one word' word-array-issue.sh <<'SH'
target=("$p" "$i")
upd=(str zz_new "$x")
state_ctx_set_many "${target[@]}" "${upd[@]}" str last_step 1
SH
  _refuses 'the leading argument $rest can be more than one word' word-unquoted-forwarded.sh <<'SH'
_f() { shift; state_ctx_set_many "$p" "$i" "$@"; }
_f $rest str branch x
SH
  _refuses 'can be more than one word' word-array-value.sh <<'SH'
state_ctx_set_many "$p" "$i" str branch "${x[@]}"
SH
  _refuses "a backtick or a \$'...' string" word-ansi-c.sh <<'SH'
state_ctx_set_many "$p" "$i" str branch $'it\'s' str zz_new x
SH
  _refuses "a backtick or a \$'...' string" word-backtick.sh <<'SH'
state_ctx_set_many "$p" "$i" str branch "`f "x"`" str zz_new x
SH
  _refuses 'a case, a comment or a here-document inside a $(...)' word-case.sh <<'SH'
state_ctx_set_many "$p" "$i" str branch "$(case a in a) f ;; esac)" str zz_new x
SH
  _refuses 'the last triplet is short' word-short.sh <<'SH'
state_ctx_set_many "$p" "$i" str branch x str zz_new
SH
  # The writer's name used as anything but a call.
  _refuses 'is not used as a plain command' name-in-a-variable.sh <<'SH'
w=state_ctx_set_many
"$w" "$p" "$i" str zz_new x
SH
  _refuses 'is not used as a plain command' name-in-an-array.sh <<'SH'
w=(state_ctx_set_many "$p" "$i")
"${w[@]}" str zz_new x
SH
  _refuses 'is not used as a plain command' name-behind-a-command.sh <<'SH'
_retry state_ctx_set_many "$p" "$i" str zz_new x
SH
  _refuses 'is not used as a plain command' name-after-an-assignment.sh <<'SH'
DEVAGENT_ACTIVE_ISSUE=Issue-1 state_ctx_set_many "$p" "$i" str zz_new x
SH
  _refuses 'is not used as a plain command' name-in-eval.sh <<'SH'
eval "state_ctx_set_many p i str zz_new x"
SH
}

@test "#1363 the spec lists the three keys with the per-issue keys" {
  local para listed k
  para="$(awk '/^Per-issue context \(/ { on = 1 } on && /^$/ { exit } on' \
    "$PLUGIN_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md" | tr -s ' \n' ' ')"
  # The key list: from the paragraph's start to the constant's name.
  listed="${para%%(\`STATE_ISSUE_KEYS\`*}"
  [ "$listed" != "$para" ]
  for k in verified_head verified_by preship_pin_head; do
    [[ "$listed" == *"\`$k\`"* ]] || { echo "not in the spec's key list: $k" >&2; return 1; }
  done
  [[ "$para" != *"keys live only in"* ]]
  # And no other key of the list is missing from the paragraph.
  for k in $STATE_ISSUE_KEYS; do
    [[ "$para" == *"\`$k\`"* ]] || { echo "not in the spec's paragraph: $k" >&2; return 1; }
  done
}
