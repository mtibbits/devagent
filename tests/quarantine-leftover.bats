#!/usr/bin/env bats
# #1277: after cleanup the state file has no active_issue but still names the
# last issue's directory in issue_dir, and a bare step script acts on it. With
# no argument, no pin and an empty slot the guards check that directory's
# QUARANTINE marker, marker-only. A file apart from quarantine-guard.bats so the
# two run side by side: the census below is slow.
# "Preservation pin" marks a leg that also passes on the code before #1277.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

KEY="github:github.com/acme/widgets#7"

setup() {
  qf_project
  D="$DEVDOC/Issue-7"
  E="$DEVDOC/Issue-8"
  STATE="$DA_HOME/state/wid.toml"
  CONFIG="$DA_HOME/config.toml"
  S="$PLUGIN_ROOT/scripts"
}

teardown() { teardown_tmp_devagent_home; }

# _tq <verb> <toml> <key> [value]: the fail-loud TOML helper (#335), never sed -i.
_tq() { python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" "$@"; }

_sha() { sha256sum "$1" | cut -d' ' -f1; }
# _tree_sha <dir>: one hash over every file's path and bytes under <dir>.
_tree_sha() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1); }

# _mark <dir> [<key>]: a screen QUARANTINE marker in <dir>.
_mark() { printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "${2:-$KEY}" > "$1/QUARANTINE"; }

# _msg [<key>]: the fixed refusal text for <key>.
_msg() { bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; quarantine_message "$1"' _ "${1:-$KEY}"; }

# _leftover [<toml-value>]: the state cleanup leaves: no active_issue, and
# issue_dir naming Issue-7 (or <toml-value>, written as it stands).
_leftover() {
  _tq unset "$STATE" active_issue
  [ $# -eq 0 ] || _tq set "$STATE" issue_dir "$1"
  if grep -qE '^active_issue *=' "$STATE"; then echo "_leftover: slot not empty" >&2; return 1; fi
  grep -qE '^issue_dir *=' "$STATE" || { echo "_leftover: no issue_dir" >&2; return 1; }
}

# _all_done: no open row in either checklist, so the scan picks nothing.
_all_done() {
  local f
  for f in "$D/checklist.md" "$E/checklist.md"; do
    sed 's/^- \[ \]/- [x]/' "$f" > "$f.n" && mv "$f.n" "$f"
  done
}

# _drive <guard-fn> [<arg>…]: an entry point in miniature, as in
# quarantine-guard.bats: trust_entry_check, the guard, then PROCEED.
_drive() {
  run --separate-stderr bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check "drive" wid
    "$1" "drive" wid "${@:2}"
    echo PROCEED' _ "$@"
}

# _refused [<key>] / _proceeds: what the last run must show.
_refused() {
  [ "$status" -eq 11 ] && [ "$output" = "" ] && [ "$stderr" = "$(_msg "${1:-$KEY}")" ] \
    || { echo "want 11: rc=$status out=$output err=$stderr" >&2; return 1; }
}
_proceeds() {
  [ "$status" -eq 0 ] && [ "$output" = PROCEED ] && [ "$stderr" = "" ] \
    || { echo "want PROCEED: rc=$status out=$output err=$stderr" >&2; return 1; }
}

@test "leftover: both guards refuse a marked issue_dir and never read the tracker (#1277)" {
  _leftover
  _mark "$D"
  local g
  for g in quarantine_guard quarantine_guard_marker; do
    _drive "$g"
    _refused
  done
  [ ! -s "$QB_DIR/calls" ]
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  for g in quarantine_guard quarantine_guard_marker; do
    : > "$QB_DIR/calls"
    _drive "$g"
    _refused
    [ "$(qf_calls | tr '\n' ' ')" = "whoami " ]
  done
  # Preservation pin: held on the tracker with no marker stays unseen here, as
  # for a scan pick (#240, #1047).
  rm "$D/QUARANTINE"
  for g in quarantine_guard quarantine_guard_marker; do
    : > "$QB_DIR/calls"
    _drive "$g"
    _proceeds
    [ "$(qf_calls | tr '\n' ' ')" = "whoami " ]
  done
  [ ! -e "$D/QUARANTINE" ]
}

@test "leftover: the issue_dir shapes that are checked (#1277)" {
  _mark "$D"
  _leftover "\"$D/\""
  _drive quarantine_guard
  _refused
  _leftover "\"$D//\""
  _drive quarantine_guard
  _refused
  # A dangling marker link counts as marked, as everywhere (#714).
  rm "$D/QUARANTINE"
  ln -s nowhere "$D/QUARANTINE"
  _leftover "\"$D\""
  _drive quarantine_guard
  _refused
  # An unmapped id is refused under its own key.
  mkdir "$DEVDOC/local-1"
  _mark "$DEVDOC/local-1" wid/local-1
  _leftover "\"$DEVDOC/local-1\""
  _drive quarantine_guard
  _refused wid/local-1
  # Taken as it stands, as stuck and unstuck take it: a relative path, and the
  # word null, name a directory here.
  mkdir "$BATS_TEST_TMPDIR/cwd"
  cd "$BATS_TEST_TMPDIR/cwd"
  local v
  for v in rel null; do
    mkdir "$v"
    _mark "$v" "wid/$v"
    _leftover "\"$v\""
    _drive quarantine_guard
    _refused "wid/$v" || { echo "issue_dir = $v" >&2; return 1; }
  done
}

@test "leftover: an issue_dir that names nothing usable is nothing to check (#1277, preservation pin)" {
  local v
  for v in '""' '"\"\""' "\"$DEVDOC/Issue-99\"" "\"$E\""; do
    _leftover "$v"
    _drive quarantine_guard
    _proceeds || { echo "issue_dir = $v" >&2; return 1; }
  done
  _tq unset "$STATE" issue_dir
  _drive quarantine_guard
  _proceeds
  # The guards run under set -e: an unparseable state file neither ends the
  # caller here nor adds a line to its stderr.
  printf 'issue_dir = = "%s"\n' "$D" > "$STATE"
  _mark "$D"
  _drive quarantine_guard
  _proceeds
}

@test "leftover: an arg or a pin, valid or not, never falls through to issue_dir (#1277)" {
  _leftover
  _mark "$D"
  _drive quarantine_guard   # control: the bare call is refused
  _refused
  # Preservation pins.
  local id g
  for id in Issue.7 Issue-8; do
    for g in quarantine_guard quarantine_guard_marker; do
      _drive "$g" "$id"
      _proceeds || { echo "$g arg $id" >&2; return 1; }
      DEVAGENT_ACTIVE_ISSUE="$id" _drive "$g"
      _proceeds || { echo "$g pin $id" >&2; return 1; }
    done
  done
}

@test "leftover: slot skips the leftover issue_dir and nothing else (#1277)" {
  _leftover
  _mark "$D"
  _drive quarantine_guard "" slto   # a misspelt word leaves the check on
  _refused
  _drive quarantine_guard "" slot
  _proceeds
  _tq set "$STATE" active_issue '"Issue-7"'
  _drive quarantine_guard "" slot
  _refused
}

@test "leftover: a scan that picks nothing falls to issue_dir, one that picks an issue does not (#1277)" {
  _leftover
  _mark "$D"
  touch -d '2026-01-01 00:00' "$D/checklist.md"
  _drive quarantine_guard "" scan   # preservation pin: the pick is Issue-8
  _proceeds
  _all_done
  _drive quarantine_guard "" scan
  _refused
}

@test "leftover: QG_ISSUE stays empty for an unmarked issue_dir (#1277, preservation pin)" {
  # revise.sh acts on QG_ISSUE, so naming the leftover issue there would change
  # what an unmarked run does.
  _leftover
  run --separate-stderr bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check "drive" wid
    quarantine_guard "drive" wid
    echo "[$QG_ISSUE]"'
  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
  [ "$stderr" = "" ]
}

# _closeout <checklist>: ship done, on_merge fired, one closeout row waiting:
# what makes sync write with an empty slot.
_closeout() {
  sed 's/^- \[ \] 18\. ship/- [x] 18. ship/; s/^- \[ \] 24\. cleanup/- [?] 24. cleanup/' "$1" > "$1.n" && mv "$1.n" "$1"
  printf -- '- 2026-12-01 10:00  sync: Issue-7 merged → on_merge landed\n' >> "$1"
}

@test "leftover: sync refuses a marked issue_dir and still ignores the pin (#1277)" {
  _leftover
  _tq set "$STATE" mr_url '"https://github.com/acme/widgets/pull/9"'
  _closeout "$D/checklist.md"
  cp -a "$D" "$BATS_TEST_TMPDIR/d"
  run --separate-stderr bash "$S/sync.sh" wid   # control: unmarked, sync writes here
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_tree_sha "$D")" != "$(_tree_sha "$BATS_TEST_TMPDIR/d")" ]
  rm -rf "$D" && cp -a "$BATS_TEST_TMPDIR/d" "$D"
  _mark "$D"
  local before
  before="$(_tree_sha "$D")"
  DEVAGENT_ACTIVE_ISSUE=Issue-8 run --separate-stderr bash "$S/sync.sh" wid
  _refused
  [ "$(_tree_sha "$D")" = "$before" ]
}

# ---- the census ----------------------------------------------------------------

# _tree_norm <dir>: _tree_sha without the marker, and with every date and time
# replaced, so two runs a minute apart compare equal.
_tree_norm() {
  (cd "$1" && find . -type f ! -name QUARANTINE | sort \
    && find . -type f ! -name QUARANTINE -print0 | sort -z | xargs -0 grep -H '') | _norm | sha256sum | cut -d' ' -f1
}
_norm() { sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}([T ][0-9]{2}:[0-9]{2}(:[0-9]{2})?([+-][0-9]{2}:[0-9]{2}|Z)?)?/DATE/g'; }

# _home_save / _home_restore: everything a script can write in this fixture: the
# devdoc, the devagent home (state, pointer, config), the source tree and the
# backend's call log.
_home_save() {
  SNAP="$BATS_TEST_TMPDIR/snap"
  mkdir "$SNAP"
  cp -a "$DEVDOC" "$SNAP/devdoc"; cp -a "$DA_HOME" "$SNAP/home"
  cp -a "$SRC" "$SNAP/src"; cp -a "$QB_DIR" "$SNAP/qb"
}
_home_restore() {
  rm -rf "$DEVDOC" "$DA_HOME" "$SRC" "$QB_DIR"
  cp -a "$SNAP/devdoc" "$DEVDOC"; cp -a "$SNAP/home" "$DA_HOME"
  cp -a "$SNAP/src" "$SRC"; cp -a "$SNAP/qb" "$QB_DIR"
}

# _neutral_copy: a copy of the plugin's scripts/ and templates/ in COPY without
# the #1277 check, so it does what the scripts did before it.
_neutral_copy() {
  COPY="$BATS_TEST_TMPDIR/plugin-copy"
  mkdir "$COPY"
  cp -r "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/templates" "$COPY/"
  printf '\n_quarantine_leftover() { return 1; }\n' >> "$COPY/scripts/lib/quarantine.sh"
  grep -v '^quarantine_guard_dir "sync"' "$PLUGIN_ROOT/scripts/sync.sh" | sed 's/^    else$/    else :/' > "$COPY/scripts/sync.sh"
}

# _leg <leg> <root> <script>: run <root>'s <script> with its argv row; its exit
# status, stdout and stderr go to $LEGS/<leg>.{rc,out,err}, <root> normalised.
# DEVAGENT_ROOT is unset: 30 scripts would source another tree's libs from it.
_leg() {
  local rc=0
  # shellcheck disable=SC2086  # argv words
  (cd "$SRC" && env -u DEVAGENT_ROOT timeout 60 bash "$2/scripts/$3.sh" ${ARGV[$3]}) \
    > "$LEGS/o" 2> "$LEGS/e" < /dev/null || rc=$?
  echo "$rc" > "$LEGS/$1.rc"
  sed "s|$2|ROOT|g" "$LEGS/o" | _norm > "$LEGS/$1.out"
  sed "s|$2|ROOT|g" "$LEGS/e" | _norm > "$LEGS/$1.err"
}
_same() { cmp -s "$LEGS/$1.rc" "$LEGS/$2.rc" && cmp -s "$LEGS/$1.out" "$LEGS/$2.out" && cmp -s "$LEGS/$1.err" "$LEGS/$2.err"; }

# _src_repo: a git source tree: main with one commit, and Issue-7's branch.
_src_repo() {
  SRC="$BATS_TEST_TMPDIR/wid"
  git -C "$SRC" init -q -b main
  git -C "$SRC" config user.email t@example.com
  git -C "$SRC" config user.name T
  git -C "$SRC" commit -q --allow-empty -m base
  git -C "$SRC" branch feat/7-widgets
}

# _census_fixture: the state cleanup leaves, with what the scripts need to get
# past their own prerequisites: a git source tree with the issue branch one
# commit ahead, the two opt-ins, a stuck row for unstuck, a question file. The
# scan would pick Issue-8, so revise is checked on that pick.
_census_fixture() {
  _src_repo
  git -C "$SRC" checkout -q feat/7-widgets
  git -C "$SRC" commit -q --allow-empty -m work
  _tq set "$STATE" baseline_sha "\"$(git -C "$SRC" rev-parse main)\""
  _tq set-bool "$CONFIG" project.wid.commit_autostage true
  _tq set-bool "$CONFIG" project.wid.born_red true
  sed 's/^- \[ \] 4\. scope/- [!] 4. scope/' "$D/checklist.md" > "$D/c" && mv "$D/c" "$D/checklist.md"
  printf 'Step:        4 scope\nReason:      fixture\n' > "$D/STUCK"
  Q="$BATS_TEST_TMPDIR/q.md"
  printf '## Question\n\nq?\n\n## Impediment\n\ni\n\n## Options\n\n- `a` (recommended) A.\n- `b` B.\n\n## Evidence\n\ne\n' > "$Q"
  _leftover
  touch -d '2026-01-01 00:00' "$D/checklist.md"
}

# _census_prep <script>: what one script needs on top of the shared fixture.
_census_prep() {
  case "$1" in
    sync) _tq set "$STATE" mr_url '"https://github.com/acme/widgets/pull/9"'
          _closeout "$D/checklist.md" ;;
  esac
}

@test "leftover census: every guard point, marked and unmarked, in the post-cleanup fixture (#1277)" {
  # A new guard point fails here until it has a row in both tables.
  #   reach  acts on the leftover issue_dir: unmarked, taking issue_dir away
  #          changes what it does. Marked: refused.
  #   early  stops, or finishes, before issue_dir matters. Marked: refused too.
  #   clear  is given another issue or directory, or asks only about the slot
  #          (pull, resume, switch). Marked: as if unmarked.
  local -A WANT=(
    [born-red]=reach [cleanup]=reach [comments]=reach [oneshot-zerodiff]=reach [preship-evidence]=reach
    [record-scope]=reach [rederive]=reach [run-suite]=reach [stuck]=reach [sync]=reach [unstuck]=reach
    [wbs-estimate]=reach
    [analyze]=early [analyze-sanitizers]=early [analyze-shellcheck]=early [analyze-static]=early
    [branch]=early [claims-check]=early [commit]=early [evidence-stamp]=early [mergemr]=early
    [mergetoall]=early [next]=early [park]=early [preship-verified-head]=early [quarantine-check]=early
    [rebaseline]=early [ship]=early [spike]=early [step-model]=early [transition-draft-start]=early
    [answer]=clear [checklist-advance]=clear [checklist-init]=clear [checklist-log]=clear
    [checklist-mark]=clear [checklist-round]=clear [checklist-stuck]=clear [checklist-unstuck]=clear
    [depends]=clear [hold]=clear [migrate-checklist-numbering]=clear [post]=clear
    [post-draft]=clear
    [preship-deferred]=clear [preship-preflight]=clear [promote-potholes]=clear [pull]=clear
    [redraft]=clear [resume]=clear [review-wave]=clear [revise]=clear [switch]=clear
  )
  _census_fixture
  local -A ARGV=(
    [born-red]="wid" [cleanup]="wid" [comments]="wid" [oneshot-zerodiff]="wid" [preship-evidence]="wid"
    [record-scope]="wid" [rederive]="wid" [run-suite]="wid" [stuck]="wid a-reason" [sync]="wid"
    [unstuck]="wid" [wbs-estimate]="confirm wid"
    [analyze]="wid" [analyze-sanitizers]="wid" [analyze-shellcheck]="wid" [analyze-static]="wid"
    [branch]="wid" [claims-check]="wid" [commit]="wid" [evidence-stamp]="wid" [mergemr]="wid"
    [mergetoall]="wid" [next]="wid" [park]="wid" [preship-verified-head]="pin wid" [quarantine-check]="wid"
    [rebaseline]="wid" [ship]="wid" [spike]="create wid" [step-model]="wid 2" [transition-draft-start]="wid"
    [answer]="wid Issue-8 01 a" [checklist-advance]="$E" [checklist-init]="--project wid $E"
    [checklist-log]="$E scope a-message" [checklist-mark]="$E 4 x" [checklist-round]="$E split status"
    [checklist-stuck]="$E a-reason" [checklist-unstuck]="--pending $E"
    [depends]="--project wid Issue-8 on Issue-9" [hold]="wid Issue-8 --step scope --reason r --question-file $Q"
    [migrate-checklist-numbering]="--dry-run $E"
    [post]="wid Issue-8 --kind comment --target acme/widget#5 --file $Q --review $Q"
    [post-draft]="wid Issue-8 --record post-draft-5"
    [preship-deferred]="wid Issue-8" [preship-preflight]="mode wid Issue-8 $E"
    [promote-potholes]="wid $E --check" [pull]="wid origin 8" [redraft]="wid Issue-8 --blob"
    [resume]="wid Issue-8" [review-wave]="wid Issue-8 mode" [revise]="wid --no-chain" [switch]="wid Issue-8"
  )
  local points
  points="$(bash -c 'for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    printf "%s\n" "${QUARANTINE_GUARD_POINTS[@]}"' | sort)"
  diff <(echo "$points") <(printf '%s\n' "${!WANT[@]}" | sort) >&2 || { echo "WANT is not the guard points" >&2; return 1; }
  diff <(echo "$points") <(printf '%s\n' "${!ARGV[@]}" | sort) >&2 || { echo "ARGV is not the guard points" >&2; return 1; }

  _neutral_copy
  _home_save
  LEGS="$BATS_TEST_TMPDIR/legs"
  mkdir "$LEGS"
  _msg > "$LEGS/msg"
  local s bad="" wrote="" got base u_tree u_dev u_state n_tree b_dev b_state d_sha st_sha
  for s in $points; do
    # N: unmarked, no issue_dir at all.
    _home_restore; _census_prep "$s"
    grep -v '^issue_dir *=' "$STATE" > "$STATE.n" && mv "$STATE.n" "$STATE"
    _leg N "$PLUGIN_ROOT" "$s"
    n_tree="$(_tree_norm "$D")"
    # B: unmarked, the copy without the check.
    _home_restore; _census_prep "$s"
    _leg B "$COPY" "$s"
    b_dev="$(_tree_norm "$DEVDOC")" b_state="$(_norm < "$STATE" | sha256sum)"
    # U: unmarked.
    _home_restore; _census_prep "$s"
    base="$(_tree_sha "$D")"
    _leg U "$PLUGIN_ROOT" "$s"
    u_tree="$(_tree_norm "$D")" u_dev="$(_tree_norm "$DEVDOC")" u_state="$(_norm < "$STATE" | sha256sum)"
    [ "$(_tree_sha "$D")" = "$base" ] || wrote+=" $s"
    # M: marked.
    _home_restore; _census_prep "$s"; _mark "$D"
    d_sha="$(_tree_sha "$D")" st_sha="$(_sha "$STATE")"
    _leg M "$PLUGIN_ROOT" "$s"

    if ! _same U N || [ "$u_tree" != "$n_tree" ]; then got=reach
    elif [ "$(cat "$LEGS/M.rc")" = 11 ]; then got=early
    elif _same M U; then got=clear
    else got=unclassified; fi
    [ "$got" = "${WANT[$s]}" ] || bad+=" $s:class=$got,want=${WANT[$s]}"
    [ "$(_tree_sha "$D")" = "$d_sha" ] || bad+=" $s:M-wrote-Issue-7"
    _same U B || bad+=" $s:unmarked-differs-from-before"
    [ "$u_dev" = "$b_dev" ] && [ "$u_state" = "$b_state" ] || bad+=" $s:unmarked-writes-differ-from-before"
    if [ "${WANT[$s]}" = clear ]; then
      [ "$(_tree_norm "$DEVDOC")" = "$u_dev" ] || bad+=" $s:M-devdoc"
      [ "$(_norm < "$STATE" | sha256sum)" = "$u_state" ] || bad+=" $s:M-state"
      case "$s" in pull|resume|switch)
        grep -qE '^active_issue *= *"Issue-8"' "$STATE" || bad+=" $s:slot-not-Issue-8" ;; esac
      # K, the control: the row reaches its guard, so `clear` is not a usage
      # error or an early stop.
      _home_restore
      case "$s" in
        pull|resume|switch) _tq set "$STATE" active_issue '"Issue-7"'; _mark "$D" ;;
        *) _mark "$E" github:github.com/acme/widgets#8 ;;
      esac
      _leg K "$PLUGIN_ROOT" "$s"
      [ "$(cat "$LEGS/K.rc")" = 11 ] || bad+=" $s:control=$(cat "$LEGS/K.rc")"
    else
      [ "$(cat "$LEGS/M.rc")" = 11 ] || bad+=" $s:M=$(cat "$LEGS/M.rc")"
      [ ! -s "$LEGS/M.out" ] || bad+=" $s:M-stdout"
      cmp -s "$LEGS/M.err" "$LEGS/msg" || bad+=" $s:M-text"
      [ "$(_sha "$STATE")" = "$st_sha" ] || bad+=" $s:M-state"
    fi
  done
  [ -z "$bad" ] || { echo "census:$bad" >&2; return 1; }
  # Control: the sweep ran, and there were writes to refuse.
  [ "$wrote" = " born-red record-scope stuck sync unstuck" ] || { echo "unmarked writers:$wrote" >&2; return 1; }
  # The copy really lacks the check, through both ways a script finds its libs
  # and in sync, which makes its own call.
  for s in stuck record-scope sync; do
    _home_restore; _census_prep "$s"; _mark "$D"
    _leg C "$COPY" "$s"
    [ "$(cat "$LEGS/C.rc")" = 0 ] || { echo "copy: $s rc=$(cat "$LEGS/C.rc")" >&2; return 1; }
  done
}

# ---- the routes ----------------------------------------------------------------

# _finished <checklist>: every row but cleanup's done.
_finished() { sed -E '/24\. cleanup/!s/^- \[ \]/- [x]/' "$1" > "$1.n" && mv "$1.n" "$1"; }

@test "leftover: cleanup, revise --retier, marker: bare stuck and unstuck refuse (#1277 reproduction)" {
  _src_repo
  _tq set "$CONFIG" project.wid.default_baseline '"main"'
  _finished "$D/checklist.md"
  run --separate-stderr bash "$S/cleanup.sh" wid
  [ "$status" -eq 0 ] || { echo "cleanup rc=$status err=$stderr" >&2; return 1; }
  run --separate-stderr bash "$S/revise.sh" wid Issue-7 --retier standard --no-chain
  [ "$status" -eq 0 ] || { echo "revise rc=$status err=$stderr" >&2; return 1; }
  [ "$(qf_get active_issue)" = "" ]
  [ "$(qf_get issue_dir)" = "$D" ]
  # Control: unmarked, bare stuck acts on Issue-7.
  run --separate-stderr bash "$S/stuck.sh" wid a-reason
  [ "$status" -eq 0 ] || { echo "stuck rc=$status err=$stderr" >&2; return 1; }
  [ -f "$D/STUCK" ]
  _mark "$D"
  local dd st s
  dd="$(_tree_sha "$D")" st="$(_sha "$STATE")"
  for s in "unstuck wid" "stuck wid a-reason"; do
    # shellcheck disable=SC2086  # argv words
    set -- $s
    run --separate-stderr bash "$S/$1.sh" "${@:2}"
    _refused || { echo "$s" >&2; return 1; }
    [ "$(_tree_sha "$D")" = "$dd" ]
    [ "$(_sha "$STATE")" = "$st" ]
  done
  rm "$D/QUARANTINE"
  run --separate-stderr bash "$S/unstuck.sh" wid
  [ "$status" -eq 0 ] || { echo "unstuck rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$D/STUCK" ]
}

@test "leftover: bare revise with nothing for the scan to pick refuses the marked issue_dir (#1277)" {
  _leftover
  _all_done
  mkdir -p "$D/revisions/r1"
  printf '# comments\n\n- fix the thing\n' > "$D/revisions/r1/comments.md"
  cp -a "$D" "$BATS_TEST_TMPDIR/d"
  # Unmarked it does what it did before (which includes a write here).
  _neutral_copy
  run --separate-stderr env -u DEVAGENT_ROOT bash "$COPY/scripts/revise.sh" wid --no-chain
  local rc="$status" err="${stderr//"$COPY"/ROOT}"
  [ "$(_tree_sha "$D")" != "$(_tree_sha "$BATS_TEST_TMPDIR/d")" ]
  rm -rf "$D" && cp -a "$BATS_TEST_TMPDIR/d" "$D"
  run --separate-stderr env -u DEVAGENT_ROOT bash "$S/revise.sh" wid --no-chain
  [ "$status" -eq "$rc" ]
  [ "${stderr//"$PLUGIN_ROOT"/ROOT}" = "$err" ]
  rm -rf "$D" && cp -a "$BATS_TEST_TMPDIR/d" "$D"
  _mark "$D"
  local dd
  dd="$(_tree_sha "$D")"
  run --separate-stderr bash "$S/revise.sh" wid --no-chain
  _refused
  [ "$(_tree_sha "$D")" = "$dd" ]
}

@test "leftover: pull still takes a trusted release of the marked issue_dir issue (#1277, preservation pin)" {
  # The way out: without pull's `slot` its own guard would refuse this pull.
  qf_policy separate
  _leftover
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 6 2002 user unlabeled
  printf 'devagent-quarantine 1\nkey %s\nreason tracker\nevent 2026-11-02T10:00:00Z 5\n' "$KEY" > "$D/QUARANTINE"
  run --separate-stderr bash "$S/pull.sh" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$D/QUARANTINE" ]
  [ "$(qf_get active_issue)" = Issue-7 ]
}

@test "leftover: cleanup clears mr_url and keeps issue_dir (#1277, preservation pin)" {
  # So a bare sync acts on the leftover only in a state edited by hand.
  _tq set "$STATE" mr_url '"https://github.com/acme/widgets/pull/9"'
  bash -c 'for l in paths io config state; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done; state_cleanup_finish wid'
  [ "$(qf_get mr_url)" = "" ]
  [ "$(qf_get issue_dir)" = "$D" ]
}
