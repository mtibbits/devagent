#!/usr/bin/env bats
# bats file_tags=gitbash
# #1234: the per-guard-and-pin hook stamp (hooks/lib/hook-common.sh). When a guard
# is off, each of the four opt-in guard hooks exits from a fresh stamp with
# builtins only; the stamp must never hide a guard the operator enabled.
#
# Sections: "helpers" calls the library functions directly; "safety", "fast",
# "per-pin" and "no process" drive the real hooks.
#
# Hook calls leave stamps under $DA_HOME/state/hook-stamps. A test that restores a
# config with an OLD mtime (the documented gap) must `rm -rf` that directory first.

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

REPO="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
LIB="$REPO/hooks/lib/hook-common.sh"

setup() {
  DA="$BATS_TEST_TMPDIR/da"
  mkdir -p "$DA/state"
  export DA_HOME="$DA"
  unset DEVAGENT_ACTIVE_PROJECT DEVAGENT_TEST_HOOK_STAMP_SEAM
  STAMPS="$DA/state/hook-stamps"
}

_now() { local n; printf -v n '%(%s)T' -1; printf '%s\n' "$n"; }

# _backdate <file…> — set each existing file's mtime to now-120, so a stamp written
# now (mtime now-2) is strictly newer and the -2 s rule cannot flake.
_backdate() {
  local f n; n=$(_now)
  for f in "$@"; do [ -e "$f" ] && touch -d "@$((n - 120))" -- "$f"; done
  return 0
}

# _put <content> — write a raw git_guard.acme stamp, mtime now-2 (fresh by mtime).
_put() {
  mkdir -p "$STAMPS"
  printf '%b' "$1" > "$STAMPS/git_guard.acme"
  touch -d "@$(( $(_now) - 2 ))" -- "$STAMPS/git_guard.acme"
}

# --- helpers ---------------------------------------------------------------------

_helper_fixture() {
  printf '[defaults]\n' > "$DA/config.toml"
  printf 'active_project = "acme"\n' > "$DA/state/_active.toml"
  _backdate "$DA/config.toml" "$DA/state/_active.toml"
  export DEVAGENT_ACTIVE_PROJECT=acme
  # shellcheck source=/dev/null
  source "$LIB"
}

@test "stamp: slow path writes the four-field line, mtime start-2 (#1234)" {
  _helper_fixture
  run hook_gate git_guard
  [ "$status" -eq 1 ]                                  # off
  local st="$STAMPS/git_guard.acme" line recorded m
  [ -f "$st" ]
  IFS= read -r line < "$st"
  [[ $line =~ ^git_guard\ acme\ off\ [1-9][0-9]*$ ]] || { echo "bad line: $line" >&2; false; }
  recorded=${line##* }
  m=$(stat -c %Y "$st")
  (( m <= recorded - 2 )) || { echo "mtime $m not <= recorded-2 ($recorded)" >&2; false; }
  (( recorded - m <= 5 )) || { echo "mtime $m too far below recorded $recorded" >&2; false; }
}

@test "stamp: fresh off → rc 0; fresh on → rc 1 (#1234)" {
  _helper_fixture
  hook_stamp_write git_guard off "$(_now)"
  run hook_stamp_check git_guard
  [ "$status" -eq 0 ]
  hook_stamp_write git_guard on "$(_now)"
  run hook_stamp_check git_guard
  [ "$status" -eq 1 ]
}

@test "stamp: each freshness condition routes to a miss (rc 2) (#1234)" {
  _helper_fixture
  local n fails=0
  # _reset <name> — a fresh off stamp (the positive control); the caller then mutates.
  _reset() {
    rm -rf "$STAMPS"
    printf '[defaults]\n' > "$DA/config.toml"
    printf 'active_project = "acme"\n' > "$DA/state/_active.toml"
    _backdate "$DA/config.toml" "$DA/state/_active.toml"
    hook_stamp_write git_guard off "$(_now)"
    hook_stamp_check git_guard || { echo "control failed before row $1" >&2; fails=$((fails + 1)); return 1; }
  }
  _miss() { local rc=0; hook_stamp_check git_guard || rc=$?; [ "$rc" -eq 2 ] || { echo "row '$1': rc $rc, want 2" >&2; fails=$((fails + 1)); }; }
  n=$(_now)
  _reset missing;      rm -f "$STAMPS/git_guard.acme";                           _miss missing
  _reset equal;        touch -r "$STAMPS/git_guard.acme" "$DA/config.toml";      _miss "equal mtimes (touch -r)"
  _reset cfgnewer;     touch "$DA/config.toml";                                  _miss "config newer"
  _reset actnewer;     touch "$DA/state/_active.toml";                           _miss "_active.toml newer"
  _reset guard;        _put "commit_guard acme off $n\n";                        _miss "guard field differs"
  _reset pin;          _put "git_guard beta off $n\n";                           _miss "pin field differs"
  _reset fifth;        _put "git_guard acme off $n extra\n";                     _miss "fifth field"
  _reset crlf;         _put "git_guard acme off $n\r\n";                         _miss "CRLF line ending"
  _reset nolf;         _put "git_guard acme off $n";                             _miss "no trailing LF"
  _reset octal;        _put "git_guard acme off 0123\n";                         _miss "epoch 0123"
  _reset digits13;     _put "git_guard acme off 1234567890123\n";                _miss "13-digit epoch"
  _reset future;       _put "git_guard acme off $((n + 3600))\n";                _miss "epoch now+3600"
  _reset age600;       _put "git_guard acme off $((n - 600))\n";                 _miss "age exactly 600"
  _reset age601;       _put "git_guard acme off $((n - 601))\n";                 _miss "age 601"
  _reset maybe;        _put "git_guard acme maybe $n\n";                         _miss "answer maybe"
  _reset dir;          rm -f "$STAMPS/git_guard.acme"; mkdir "$STAMPS/git_guard.acme"; _miss "stamp is a directory"
  [ "$fails" -eq 0 ]
}

@test "stamp: age 599 and t == now stay fresh (#1234)" {
  _helper_fixture
  # Spin to the start of a second so the 599 row cannot cross a boundary mid-test.
  local s n; s=$(_now); n=$s
  while [ "$n" = "$s" ]; do printf -v n '%(%s)T' -1; done
  _put "git_guard acme off $((n - 599))\n"
  run hook_stamp_check git_guard
  [ "$status" -eq 0 ] || { echo "age 599: rc $status" >&2; false; }
  _put "git_guard acme off $(_now)\n"
  run hook_stamp_check git_guard
  [ "$status" -eq 0 ] || { echo "t == now: rc $status" >&2; false; }
}

@test "stamp: an on stamp with config.toml absent is a miss; an off stamp stays fresh (#1234)" {
  _helper_fixture
  hook_stamp_write git_guard on "$(_now)"
  rm -f "$DA/config.toml"
  run hook_stamp_check git_guard
  [ "$status" -eq 2 ]
  printf '[defaults]\n' > "$DA/config.toml"; _backdate "$DA/config.toml"
  hook_stamp_write git_guard off "$(_now)"
  rm -f "$DA/config.toml"
  run hook_stamp_check git_guard
  [ "$status" -eq 0 ]
}

@test "stamp: invalid pins never read or write a stamp (#1234)" {
  _helper_fixture
  printf '[defaults]\ngit_guard = true\n' > "$DA/config.toml"; _backdate "$DA/config.toml"
  # Decoys a traversal or a placeholder collision would read: each says "off".
  mkdir -p "$STAMPS/git_guard.a"
  local n; n=$(_now)
  printf 'git_guard _pointer off %s\n' "$n" > "$STAMPS/git_guard._pointer"
  printf 'git_guard a/b off %s\n' "$n" > "$STAMPS/git_guard.a/b"
  touch -d "@$((n - 2))" -- "$STAMPS/git_guard._pointer" "$STAMPS/git_guard.a/b"
  local before after p he hg long
  long=$(printf 'a%.0s' {1..65})
  before=$(cd "$STAMPS" && find . | LC_ALL=C sort)
  for p in 'a/b' '_pointer' '.x' 'a b' "$long"; do
    export DEVAGENT_ACTIVE_PROJECT="$p"
    if hook_enabled git_guard; then he=0; else he=1; fi
    if hook_gate git_guard; then hg=0; else hg=1; fi
    [ "$he" -eq "$hg" ] || { echo "pin '$p': hook_gate=$hg hook_enabled=$he" >&2; false; }
    [ "$hg" -eq 0 ] || { echo "pin '$p': a decoy stamp hid the enabled guard" >&2; false; }
  done
  after=$(cd "$STAMPS" && find . | LC_ALL=C sort)
  [ "$before" = "$after" ] || { echo "stamps changed:"$'\n'"$after" >&2; false; }
}

@test "stamp: no state dir → nothing written, decision unchanged (#1234)" {
  _helper_fixture
  rm -rf "$DA/state"
  local he hg cfg
  for cfg in '[defaults]' $'[defaults]\ngit_guard = true'; do
    printf '%s\n' "$cfg" > "$DA/config.toml"
    if hook_enabled git_guard; then he=0; else he=1; fi
    if hook_gate git_guard; then hg=0; else hg=1; fi
    [ "$he" -eq "$hg" ]
  done
  [ ! -e "$DA/state" ]
}

_shims() {   # _shims <dir> <rc> <name…> — argv-logging shims; rc 0 execs the real tool
  local d="$1" rc="$2" name real; shift 2
  mkdir -p "$d"
  for name in "$@"; do
    real=$(command -v "$name")
    if [ "$rc" -eq 0 ]; then
      printf '#!%s\nprintf "%%s\\n" "${0##*/} $*" >> "%s"\nexec "%s" "$@"\n' "$BASH" "$d/log" "$real" > "$d/$name"
    else
      printf '#!%s\nprintf "%%s\\n" "${0##*/} $*" >> "%s"\nexit %s\n' "$BASH" "$d/log" "$rc" > "$d/$name"
    fi
    chmod +x "$d/$name"
  done
}

@test "stamp: written by rename (shim traffic) (#1234)" {
  _helper_fixture
  mkdir -p "$STAMPS"
  _shims "$BATS_TEST_TMPDIR/shim" 0 touch mv
  local start; start=$(_now)
  PATH="$BATS_TEST_TMPDIR/shim:$PATH" hook_stamp_write git_guard off "$start"
  local log; log=$(cat "$BATS_TEST_TMPDIR/shim/log")
  local re_t="^touch -d @$((start - 2)) -- $STAMPS/\\.git_guard\\.acme\\.[0-9]+\\.tmp$"
  local l1 l2; l1=$(sed -n 1p <<<"$log"); l2=$(sed -n 2p <<<"$log")
  [[ $l1 =~ $re_t ]] || { echo "first: $l1" >&2; false; }
  local tmp=${l1##* }
  [ "$l2" = "mv -fT -- $tmp $STAMPS/git_guard.acme" ] || { echo "second: $l2" >&2; false; }
  [ -f "$STAMPS/git_guard.acme" ]
  [ ! -e "$tmp" ]
}

@test "stamp: touch failure / mv failure leave no stamp and no temp (#1234)" {
  _helper_fixture
  mkdir -p "$STAMPS"
  local tool he hg cfg
  for tool in touch mv; do
    rm -rf "$BATS_TEST_TMPDIR/shim"; _shims "$BATS_TEST_TMPDIR/shim" 1 "$tool"
    for cfg in '[defaults]' $'[defaults]\ngit_guard = true'; do
      rm -rf "$STAMPS"; mkdir -p "$STAMPS"
      printf '%s\n' "$cfg" > "$DA/config.toml"; _backdate "$DA/config.toml"
      if hook_enabled git_guard; then he=0; else he=1; fi
      if PATH="$BATS_TEST_TMPDIR/shim:$PATH" hook_gate git_guard; then hg=0; else hg=1; fi
      [ "$he" -eq "$hg" ] || { echo "$tool failure changed the decision" >&2; false; }
      [ -z "$(ls -A "$STAMPS")" ] || { echo "$tool failure left: $(ls -A "$STAMPS")" >&2; false; }
    done
  done
}

@test "stamp: a directory at the stamp path leaves no temp file (#1234)" {
  _helper_fixture
  mkdir -p "$STAMPS/git_guard.acme"
  hook_stamp_write git_guard off "$(_now)"
  [ -d "$STAMPS/git_guard.acme" ]
  [ -z "$(ls -A "$STAMPS/git_guard.acme")" ]
  [ "$(ls -A "$STAMPS")" = git_guard.acme ]
}

@test "stamp: HOOK_STAMP_MAX_AGE is 600 and ignores the environment (#1234)" {
  run env HOOK_STAMP_MAX_AGE=5 bash -c 'source "$1"; printf "%s" "$HOOK_STAMP_MAX_AGE"' _ "$LIB"
  [ "$status" -eq 0 ]
  [ "$output" = 600 ]
}

# --- safety / fast: the real hooks ------------------------------------------------
#
# One git repo SRC (a dirty tracked file and an untracked file), [project.acme] and
# [project.beta] both pointing at it, and state/<p>.toml with an active issue, so
# every hook can deny: git-guard on `git stash`, active-pointer-guard on a Write to
# the pointer (pinned only), commit-guard on an unsigned `git commit`, and
# preship-dirty-tree (PostToolUse, exit 2 = surface) on a ship.sh run.

HOOKS=(git-guard active-pointer-guard commit-guard preship-dirty-tree)

_key() { local h="${1//-/_}"; printf '%s\n' "$h"; }

_safety_fixture() {
  SRC="$BATS_TEST_TMPDIR/src"
  mkdir -p "$SRC"
  git -C "$SRC" init -q
  ( cd "$SRC" && echo base > f && git add f \
      && git -c user.email=t@t -c user.name=t commit -q -m base && echo dirty >> f && echo n > new.txt )
  printf 'active_issue = "Issue-1"\n' > "$DA/state/acme.toml"
  printf 'active_issue = "Issue-1"\n' > "$DA/state/beta.toml"
  printf '#!%s\nprintf "%%s\\n" "$1" >> "%s"\n' "$BASH" "$BATS_TEST_TMPDIR/slow.log" > "$BATS_TEST_TMPDIR/logger"
  chmod +x "$BATS_TEST_TMPDIR/logger"
  SEAM="$BATS_TEST_TMPDIR/logger"
  _cfg
}

# _cfg [--proj <name>] [--def-off <name>] <key…> — rewrite config.toml (never backdates).
# Keys go in [defaults], or under [project.<name>] with --proj; --def-off <name>
# writes `<key> = false` under [project.<name>] for every key.
_cfg() {
  local proj='' off='' k
  while [ $# -gt 0 ]; do
    case $1 in --proj) proj=$2; shift 2 ;; --def-off) off=$2; shift 2 ;; *) break ;; esac
  done
  {
    printf '[defaults]\n'
    [ -n "$proj" ] || for k in "$@"; do printf '%s = true\n' "$k"; done
    for p in acme beta; do
      printf '[project.%s]\nsource_dir = "%s"\n' "$p" "$SRC"
      [ "$proj" = "$p" ] && for k in "$@"; do printf '%s = true\n' "$k"; done
      [ "$off" = "$p" ] && for k in "$@"; do printf '%s = false\n' "$k"; done
    done
  } > "$DA/config.toml"
  return 0
}

_input() {
  case $1 in
    git-guard)            printf '{"tool_name":"Bash","tool_input":{"command":"git stash"},"cwd":"%s"}' "$SRC" ;;
    active-pointer-guard) printf '{"tool_name":"Write","tool_input":{"file_path":"%s/state/_active.toml","content":"x"},"cwd":"%s"}' "$DA" "$SRC" ;;
    commit-guard)         printf '{"tool_name":"Bash","tool_input":{"command":"git commit -m x"},"cwd":"%s"}' "$SRC" ;;
    preship-dirty-tree)   printf '{"tool_name":"Bash","tool_input":{"command":"bash scripts/ship.sh x"},"cwd":"%s"}' "$SRC" ;;
  esac
}

# _hook <name> — run the real hook with its input; the seam is set per invocation.
_hook() {
  local h=$1
  run env DEVAGENT_TEST_HOOK_STAMP_SEAM="$SEAM" bash "$REPO/hooks/$h.sh" <<<"$(_input "$h")"
}

_slow() { if [ -f "$BATS_TEST_TMPDIR/slow.log" ]; then grep -c . "$BATS_TEST_TMPDIR/slow.log" || true; else echo 0; fi; }

_rm_nag() { rm -f "$SRC/.git/devagent-preship-nag"; }

# _stamp_path <hook> — the stamp this session's pin names.
_stamp_path() {
  local pin="${DEVAGENT_ACTIVE_PROJECT:-}"
  [ -n "$pin" ] || { [ -f "$DA/state/_active.toml" ] && pin=_pointer || pin=_nopointer; }
  printf '%s\n' "$STAMPS/$(_key "$1").$pin"
}

# _assert_fresh_off <hook> — prime, then: the stamp exists and says off, and a second
# call exits 0 from the fast path (no slow.log line).
_assert_fresh_off() {
  local h=$1 st a b p ans
  _hook "$h"
  st=$(_stamp_path "$h")
  [ -f "$st" ] || { echo "$h: no stamp at $st after priming" >&2; return 1; }
  read -r _ p ans _ < "$st"
  [ "$ans" = off ] || { echo "$h: stamp says '$ans', want off" >&2; return 1; }
  a=$(_slow)
  _hook "$h"
  b=$(_slow)
  [ "$status" -eq 0 ] || { echo "$h: fresh-off call exited $status" >&2; return 1; }
  [ "$a" = "$b" ] || { echo "$h: fresh-off call took the slow path" >&2; return 1; }
}

_assert_denies() {
  local h=$1
  _hook "$h"
  [ "$status" -eq 2 ] || { echo "$h: want deny (2), got $status: $output" >&2; return 1; }
  if [ "$h" = preship-dirty-tree ]; then
    [[ $output == *new.txt* ]] || { echo "$h: deny without the file list: $output" >&2; return 1; }
  fi
}

_backdate_inputs() { _backdate "$DA/config.toml" "$DA/state/_active.toml"; }

_reset_hook() { rm -rf "$STAMPS" "$BATS_TEST_TMPDIR/slow.log"; _rm_nag; }

@test "safety: an edit enabling the guard → next call denies (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local h
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg; _backdate_inputs
    _assert_fresh_off "$h"
    _cfg "$(_key "$h")"
    _assert_denies "$h"
  done
}

@test "safety: an edit with mtime equal to the stamp's (touch -r) → next call denies (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local h
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg; _backdate_inputs
    _assert_fresh_off "$h"
    _cfg "$(_key "$h")"
    touch -r "$(_stamp_path "$h")" "$DA/config.toml"
    _assert_denies "$h"
  done
}

@test "safety: an edit during a rebuild (seam) → next call denies (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local h st n p a
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg; _backdate_inputs
    _assert_fresh_off "$h"
    # Age the stamp (content epoch past the bound, mtime still fresh) to force a rebuild.
    st=$(_stamp_path "$h"); n=$(_now)
    printf '%s acme off %s\n' "$(_key "$h")" "$((n - 700))" > "$st"; touch -d "@$((n - 2))" "$st"
    # The seam enables the guard mid-rebuild: after the decision, before the rename.
    _cfg "$(_key "$h")"; cp "$DA/config.toml" "$BATS_TEST_TMPDIR/cfg.on"; _cfg; _backdate_inputs
    printf '#!%s\ncp "%s" "%s"\n' "$BASH" "$BATS_TEST_TMPDIR/cfg.on" "$DA/config.toml" > "$BATS_TEST_TMPDIR/enabler"
    chmod +x "$BATS_TEST_TMPDIR/enabler"
    SEAM="$BATS_TEST_TMPDIR/enabler" _hook "$h"
    [ "$status" -eq 0 ] || { echo "$h: the rebuilding call should still allow, got $status" >&2; false; }
    read -r _ p a _ < "$st"; [ "$a" = off ] || { echo "$h: rebuilt stamp says $a" >&2; false; }
    SEAM="$BATS_TEST_TMPDIR/logger"
    _assert_denies "$h"
  done
}

@test "safety: a changed env pin → next call denies (#1234)" {
  _safety_fixture
  local h
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg --proj beta "$(_key "$h")"; _backdate_inputs
    export DEVAGENT_ACTIVE_PROJECT=acme
    _assert_fresh_off "$h"
    export DEVAGENT_ACTIVE_PROJECT=beta
    _assert_denies "$h"
  done
}

@test "safety: a changed _active.toml → next call denies (#1234)" {
  _safety_fixture
  unset DEVAGENT_ACTIVE_PROJECT
  local h
  # active-pointer-guard fires only under an env pin, so an unpinned leg cannot deny.
  for h in git-guard commit-guard preship-dirty-tree; do
    _reset_hook; _cfg --proj beta "$(_key "$h")"
    printf 'active_project = "acme"\n' > "$DA/state/_active.toml"; _backdate_inputs
    _assert_fresh_off "$h"
    printf 'active_project = "beta"\n' > "$DA/state/_active.toml"
    _assert_denies "$h"
  done
}

@test "safety: deleting _active.toml → next call denies (#1234)" {
  _safety_fixture
  unset DEVAGENT_ACTIVE_PROJECT
  local h
  # Unpinned with no pointer, active-pointer-guard (pin only) and commit-guard (needs
  # an active project) cannot deny at all; the two hooks that can are covered.
  for h in git-guard preship-dirty-tree; do
    _reset_hook; _cfg --def-off acme "$(_key "$h")"
    printf 'active_project = "acme"\n' > "$DA/state/_active.toml"; _backdate_inputs
    _assert_fresh_off "$h"
    rm -f "$DA/state/_active.toml"
    _assert_denies "$h"
  done
}

# _aged_leg <hook> <offset> — guard ON in a config backdated before an "off" stamp
# whose recorded time is now+<offset>.
_aged_leg() {
  local h=$1 off=$2 n st
  _reset_hook; _cfg "$(_key "$h")"; _backdate_inputs
  n=$(_now); st=$(_stamp_path "$h"); mkdir -p "$STAMPS"
  printf '%s acme off %s\n' "$(_key "$h")" "$((n + off))" > "$st"; touch -d "@$((n - 2))" "$st"
}

@test "safety: a stamp older than the bound → next call denies (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local h a
  for h in "${HOOKS[@]}"; do
    _aged_leg "$h" -601
    _assert_denies "$h"
    _aged_leg "$h" -30        # control: inside the bound, the same stamp answers
    a=$(_slow); _hook "$h"
    [ "$status" -eq 0 ] && [ "$(_slow)" = "$a" ] || { echo "$h: control (age 30) did not allow from the fast path" >&2; false; }
  done
}

@test "safety: a stamp dated in the future → next call denies (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local h a
  for h in "${HOOKS[@]}"; do
    _aged_leg "$h" 3600
    _assert_denies "$h"
    _aged_leg "$h" -30
    a=$(_slow); _hook "$h"
    [ "$status" -eq 0 ] && [ "$(_slow)" = "$a" ] || { echo "$h: control (age 30) did not allow from the fast path" >&2; false; }
  done
}

@test "fast: a fresh on stamp skips the gate and runs the body (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local h a st p ans
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg "$(_key "$h")"; _backdate_inputs
    # Prime with the override (preship's nag marker would silence a second fire).
    DEVAGENT_PRESHIP_DIRTY_TREE_OVERRIDE=1 _hook "$h"
    st=$(_stamp_path "$h"); read -r _ p ans _ < "$st"
    [ "$ans" = on ] || { echo "$h: primed stamp says $ans" >&2; false; }
    a=$(_slow); _rm_nag
    _assert_denies "$h"
    [ "$(_slow)" = "$a" ] || { echo "$h: a fresh on stamp took the slow path" >&2; false; }
  done
}

@test "fast: a fresh off stamp exits 0 without reading stdin (#1234)" {
  [ "$(uname -s)" = Linux ] || skip "FIFO hold is Linux-only"
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local h fifo="$BATS_TEST_TMPDIR/in.fifo"
  mkfifo "$fifo"
  exec 7<>"$fifo"                       # held open read-write (fd 7: bats owns fd 3)
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg; _backdate_inputs
    _assert_fresh_off "$h"
    run timeout 5 bash "$REPO/hooks/$h.sh" < "$fifo"
    [ "$status" -eq 0 ] || { echo "$h: exited $status (124 = blocked on stdin)" >&2; exec 7>&-; false; }
  done
  exec 7>&-
}

@test "git-guard: unloadable lib → today's gate still denies (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  mkdir -p "$BATS_TEST_TMPDIR/nolib"
  cp "$REPO/hooks/git-guard.sh" "$BATS_TEST_TMPDIR/nolib/"
  _cfg git_guard
  run bash "$BATS_TEST_TMPDIR/nolib/git-guard.sh" <<<"$(_input git-guard)"
  [ "$status" -eq 2 ]
  _cfg
  run bash "$BATS_TEST_TMPDIR/nolib/git-guard.sh" <<<"$(_input git-guard)"
  [ "$status" -eq 0 ]
}

@test "git-guard: a lib that loads without hook_gate → today's gate still denies (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  mkdir -p "$BATS_TEST_TMPDIR/partlib/lib"
  cp "$REPO/hooks/git-guard.sh" "$BATS_TEST_TMPDIR/partlib/"
  printf '# a partial install: sources fine, defines no hook_gate\n' > "$BATS_TEST_TMPDIR/partlib/lib/hook-common.sh"
  _cfg git_guard
  run bash "$BATS_TEST_TMPDIR/partlib/git-guard.sh" <<<"$(_input git-guard)"
  [ "$status" -eq 2 ]
  _cfg
  run bash "$BATS_TEST_TMPDIR/partlib/git-guard.sh" <<<"$(_input git-guard)"
  [ "$status" -eq 0 ]
}

# --- per-pin ----------------------------------------------------------------------

@test "per-pin: two pins alternating keep their own stamps (#1234)" {
  _safety_fixture
  local h pin
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg; _backdate_inputs
    for _ in 1 2 3; do
      for pin in acme beta; do
        DEVAGENT_ACTIVE_PROJECT=$pin _hook "$h"
        [ "$status" -eq 0 ] || { echo "$h/$pin: exited $status" >&2; false; }
      done
    done
    [ "$(_slow)" -eq 2 ] || { echo "$h: $(_slow) slow paths for 6 alternating calls, want 2" >&2; false; }
    [ -f "$STAMPS/$(_key "$h").acme" ] && [ -f "$STAMPS/$(_key "$h").beta" ]
  done
}

@test "per-pin: a case-variant pin never reads the other's answer (#1234)" {
  _safety_fixture
  printf 'active_issue = "Issue-1"\n' > "$DA/state/Devagent.toml"
  local h k a lo up
  for h in "${HOOKS[@]}"; do
    _reset_hook; k=$(_key "$h")
    printf '[defaults]\n[project.devagent]\nsource_dir = "%s"\n[project.Devagent]\nsource_dir = "%s"\n' "$SRC" "$SRC" > "$DA/config.toml"
    _backdate_inputs
    DEVAGENT_ACTIVE_PROJECT=devagent _assert_fresh_off "$h"
    lo="$STAMPS/$k.devagent"; up="$STAMPS/$k.Devagent"
    # A case-insensitive filesystem (NTFS under Git Bash) already shares the file.
    [ "$lo" -ef "$up" ] || cp -p "$lo" "$up"
    # Enable the guard for Devagent only, in a config dated BEFORE the stamp, so the
    # mtime rule passes and only the content check (pin field) can protect the call.
    printf '[defaults]\n[project.devagent]\nsource_dir = "%s"\n[project.Devagent]\nsource_dir = "%s"\n%s = true\n' "$SRC" "$SRC" "$k" > "$DA/config.toml"
    _backdate "$DA/config.toml"
    a=$(_slow)
    DEVAGENT_ACTIVE_PROJECT=Devagent _assert_denies "$h"
    [ "$(_slow)" -eq $((a + 1)) ] || { echo "$h: case-variant call did not take the slow path" >&2; false; }
  done
}

# --- no process -------------------------------------------------------------------

@test "no process: a fresh off stamp → the PATH shim records no program start (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local shim="$BATS_TEST_TMPDIR/pshim" name real h
  mkdir -p "$shim"
  for name in awk cat python3 jq grep sed git dirname mkdir mv touch rm md5sum date stat env timeout; do
    real=$(command -v "$name") || continue
    printf '#!%s\nprintf "%%s\\n" "${0##*/}" >> "%s"\nexec "%s" "$@"\n' "$BASH" "$shim/log" "$real" > "$shim/$name"
    chmod +x "$shim/$name"
  done
  _pshim_run() {   # PATH narrowed to the shims for the hook only
    ( command_not_found_handle() { printf 'missing:%s\n' "$1" >> "$shim/log"; return 127; }
      export -f command_not_found_handle
      PATH="$shim" "$BASH" "$REPO/hooks/$1.sh" <<<"$(_input "$1")" >/dev/null 2>&1 )
  }
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg; _backdate_inputs
    _assert_fresh_off "$h"
    rm -f "$shim/log"
    _pshim_run "$h" || true
    [ ! -s "$shim/log" ] || { echo "$h: fast path started: $(tr '\n' ' ' < "$shim/log")" >&2; false; }
    # Control: with the stamps deleted, the same run starts at least one program.
    rm -rf "$STAMPS"; rm -f "$shim/log"
    _pshim_run "$h" || true
    [ -s "$shim/log" ] || { echo "$h: control logged no program — the shim cannot see starts" >&2; false; }
  done
}

@test "no process: strace sees one execve and zero forks on the fast path (#1234)" {
  [ "$(uname -s)" = Linux ] || skip "strace leg is Linux-only"
  command -v strace >/dev/null || skip "strace not installed"
  strace -qq -e trace=execve -o /dev/null true 2>/dev/null || skip "strace cannot trace here"
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local h log="$BATS_TEST_TMPDIR/strace.log" ex fk
  _trace() {
    strace -f -qq -e trace=execve,clone,clone3,fork,vfork -o "$log" "$BASH" "$REPO/hooks/$1.sh" <<<"$(_input "$1")" >/dev/null 2>&1 || true
    ex=$(grep -cE 'execve\(.*\) = 0' "$log" || true)
    fk=$(grep -cE '(^|[[:space:]])(clone|clone3|fork|vfork)\(' "$log" || true)
  }
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg; _backdate_inputs
    _assert_fresh_off "$h"
    _trace "$h"
    [ "$ex" -eq 1 ] && [ "$fk" -eq 0 ] || { echo "$h: execve=$ex forks=$fk"; cat "$log"; false; } >&2
    rm -rf "$STAMPS"              # control: the slow path forks
    _trace "$h"
    [ "$fk" -ge 1 ] || { echo "$h: control saw no fork"; cat "$log"; false; } >&2
  done
}

# --- final-review fixes -----------------------------------------------------------

@test "fail-open: an inherited errexit (SHELLOPTS) never turns a stamp answer into a deny (#1234)" {
  _safety_fixture
  export DEVAGENT_ACTIVE_PROJECT=acme
  local h
  for h in "${HOOKS[@]}"; do
    _reset_hook; _cfg; _backdate_inputs
    run env SHELLOPTS=errexit bash "$REPO/hooks/$h.sh" <<<"$(_input "$h")"     # cold: no stamp
    [ "$status" -eq 0 ] || { echo "$h cold under errexit: $status" >&2; false; }
    run env SHELLOPTS=errexit bash "$REPO/hooks/$h.sh" <<<"$(_input "$h")"     # warm: fresh off
    [ "$status" -eq 0 ] || { echo "$h warm under errexit: $status" >&2; false; }
  done
  # A fresh "on" stamp with a non-matching command still allows.
  _reset_hook; _cfg git_guard; _backdate_inputs
  local ls_in; ls_in=$(printf '{"tool_input":{"command":"ls -la"},"cwd":"%s"}' "$SRC")
  run env SHELLOPTS=errexit bash "$REPO/hooks/git-guard.sh" <<<"$ls_in"
  [ "$status" -eq 0 ] || { echo "git-guard cold-on under errexit: $status" >&2; false; }
  run env SHELLOPTS=errexit bash "$REPO/hooks/git-guard.sh" <<<"$ls_in"
  [ "$status" -eq 0 ] || { echo "git-guard warm-on under errexit: $status" >&2; false; }
}

@test "stamp: an unpinned decision that resolved a project never writes a _nopointer stamp (#1234)" {
  _helper_fixture
  unset DEVAGENT_ACTIVE_PROJECT
  rm -f "$DA/state/_active.toml"                     # no pointer at write time → _nopointer
  # The pointer appeared and vanished within the decision: the decision read project acme.
  hook_stamp_write git_guard off "$(_now)" _nopointer acme
  [ ! -e "$STAMPS/git_guard._nopointer" ]
  # Control: a decision that resolved no project writes the stamp.
  hook_stamp_write git_guard off "$(_now)" _nopointer ''
  [ -f "$STAMPS/git_guard._nopointer" ]
}
