#!/usr/bin/env bats
# bats file_tags=gitbash
# #453: the hooks scaffold — shared conventions in hooks/lib/hook-common.sh that the
# guard children (#454/#455/#457) and the SessionStart child (#456) inherit. Pins the
# #352 contract at the SCAFFOLD level: opt-in default-off gate, per-call override,
# fail-open reads, and drift-parity of the generalized gate with git-guard.sh's
# reference gate.

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

REPO="${BATS_TEST_DIRNAME}/.."
LIB="$REPO/hooks/lib/hook-common.sh"

setup() {
  DA="$BATS_TEST_TMPDIR/da"
  mkdir -p "$DA/state"
  export DA_HOME="$DA"
  unset DEVAGENT_ACTIVE_PROJECT
  # shellcheck source=/dev/null
  source "$LIB"
}

_cfg() { printf '%s\n' "$1" > "$DA/config.toml"; }
_active() { printf 'active_project = "%s"\n' "$1" > "$DA/state/_active.toml"; }

@test "hook_enabled: default-off — no config key ⇒ disabled (#453)" {
  _cfg "[defaults]"
  run hook_enabled myguard
  [ "$status" -ne 0 ]
}

@test "hook_enabled: opt-in via [defaults] key = true (#453)" {
  _cfg $'[defaults]\nmyguard = true'
  run hook_enabled myguard
  [ "$status" -eq 0 ]
}

@test "hook_enabled: a non-bare line (trailing comment) does NOT enable (#432 strictness) (#453)" {
  _cfg $'[defaults]\nmyguard = true  # note'
  run hook_enabled myguard
  [ "$status" -ne 0 ]
}

@test "hook_enabled: [project.<active>] override wins over [defaults] (#453)" {
  _cfg $'[defaults]\nmyguard = true\n[project.volk]\nmyguard = false'
  _active volk
  run hook_enabled myguard
  [ "$status" -ne 0 ]   # project false beats defaults true
  _cfg $'[defaults]\n[project.volk]\nmyguard = true'
  run hook_enabled myguard
  [ "$status" -eq 0 ]   # project true, defaults absent
}

@test "hook_enabled: env pin resolves the active project over the pointer (#433) (#453)" {
  _cfg $'[defaults]\n[project.acme]\nmyguard = true'
  _active someoneelse
  export DEVAGENT_ACTIVE_PROJECT=acme
  run hook_enabled myguard
  [ "$status" -eq 0 ]
}

@test "hook_enabled: fail-open — unreadable/missing config ⇒ disabled (#453)" {
  export DA_HOME="$BATS_TEST_TMPDIR/nope"
  run hook_enabled myguard
  [ "$status" -ne 0 ]
}

@test "hook_overridden: 0 iff the named override env is non-empty (#453)" {
  unset MY_OVERRIDE
  run hook_overridden MY_OVERRIDE
  [ "$status" -ne 0 ]
  export MY_OVERRIDE=1
  run hook_overridden MY_OVERRIDE
  [ "$status" -eq 0 ]
}

@test "hook_read_input: echoes stdin and fails open on empty (#453)" {
  run bash -c "source '$LIB'; printf '%s' 'hello' | hook_read_input"
  [ "$status" -eq 0 ] && [ "$output" = "hello" ]
  run bash -c "source '$LIB'; hook_read_input < /dev/null"
  [ "$status" -eq 0 ] && [ -z "$output" ]
}

@test "hook_json_field: extracts a tool_input field, empty on garbage (#453)" {
  run bash -c "source '$LIB'; hook_json_field '{\"tool_input\":{\"command\":\"git status\"}}' 'tool_input.command'"
  [ "$output" = "git status" ]
  run bash -c "source '$LIB'; hook_json_field 'not json' 'tool_input.command'"
  [ -z "$output" ]
}

@test "hook_enabled: a regex-metachar key matches LITERALLY, not as a pattern (#453 redmr)" {
  # Guard against the dynamic-regex divergence: key `my.guard` must NOT match a
  # config line `myXguard = true` (the `.` must be literal, not any-char).
  _cfg $'[defaults]\nmyXguard = true'
  run hook_enabled 'my.guard'
  [ "$status" -ne 0 ] || { echo "hook_enabled over-matched a metachar key against a different line" >&2; return 1; }
  # And the exact key still enables.
  _cfg $'[defaults]\nmy.guard = true'
  run hook_enabled 'my.guard'
  [ "$status" -eq 0 ]
}

@test "hook_json_field: null/non-string extracts to EMPTY (mirrors jq // empty) (#453 redmr)" {
  run bash -c "source '$LIB'; hook_json_field '{\"tool_input\":{\"command\":null}}' 'tool_input.command'"
  [ -z "$output" ] || { echo "null command should extract empty, got: $output" >&2; return 1; }
  run bash -c "source '$LIB'; hook_json_field '{\"tool_input\":{\"command\":42}}' 'tool_input.command'"
  [ -z "$output" ]
  run bash -c "source '$LIB'; hook_json_field '{\"tool_input\":{}}' 'tool_input.command'"
  [ -z "$output" ]
}

@test "gate parity (DIFFERENTIAL): hook_enabled agrees with git-guard.sh's real gate (#453/#432)" {
  # The real behavioral-equivalence test: git-guard.sh DENIES a deny-shape on a dirty
  # tree iff its git_guard gate is ON, so its exit(2) is an observable of the gate.
  # Assert hook_enabled git_guard tracks git-guard's actual gate decision across
  # fixtures (not a grep for a shared token).
  local repo="$BATS_TEST_TMPDIR/gg"; mkdir -p "$repo"
  git -C "$repo" init -q >/dev/null
  ( cd "$repo" && echo base > f && git add f \
      && git -c user.email=t@t -c user.name=t commit -q -m base && echo dirty >> f )
  local GG="$REPO/hooks/git-guard.sh"
  # returns 0 iff git-guard denies (exit 2) a deny-shape on the dirty repo
  _gg_deny() {
    printf '{"tool_input":{"command":"git stash"},"cwd":"%s"}' "$repo" | bash "$GG"
    [ "$?" -eq 2 ]
  }
  local he gg fixture
  for fixture in \
    '[defaults]' \
    $'[defaults]\ngit_guard = true' \
    $'[defaults]\ngit_guard = true  # note'; do
    printf '%s\n' "$fixture" > "$DA/config.toml"
    if hook_enabled git_guard; then he=1; else he=0; fi
    if _gg_deny;            then gg=1; else gg=0; fi
    [ "$he" -eq "$gg" ] || { echo "gate divergence for fixture <<<$fixture>>>: hook_enabled=$he git-guard=$gg" >&2; return 1; }
  done
}

@test "gate parity: hook_gate tracks hook_enabled across config edits (#1234)" {
  # A cold call (no stamp: the slow path writes one) and a warm call (the fresh stamp
  # answers) must both equal hook_enabled. The config is backdated so the warm call
  # really reads the stamp; the stamps are cleared per fixture because a backdated
  # config is exactly the documented old-mtime gap the age bound covers.
  local fixture he c1 c2
  for fixture in \
    '[defaults]' \
    $'[defaults]\ngit_guard = true' \
    $'[defaults]\ngit_guard = true  # note' \
    $'[defaults]\ngit_guard = true\n[project.acme]\ngit_guard = false'; do
    rm -rf "$DA/state/hook-stamps"
    printf '%s\n' "$fixture" > "$DA/config.toml"
    _active acme
    touch -d "@$(( $(date +%s) - 120 ))" "$DA/config.toml" "$DA/state/_active.toml"
    if hook_enabled git_guard; then he=0; else he=1; fi
    if hook_gate git_guard;    then c1=0; else c1=1; fi
    [ -f "$DA/state/hook-stamps/git_guard._pointer" ] || { echo "cold call wrote no stamp for <<<$fixture>>>" >&2; return 1; }
    if hook_gate git_guard;    then c2=0; else c2=1; fi
    [ "$he" -eq "$c1" ] && [ "$he" -eq "$c2" ] \
      || { echo "fixture <<<$fixture>>>: hook_enabled=$he cold=$c1 warm=$c2" >&2; return 1; }
  done
}

@test "hook_enabled: no subshell under a pin (#1234)" {
  [ "$(uname -s)" = Linux ] || skip "strace leg is Linux-only"
  command -v strace >/dev/null || skip "strace not installed"
  strace -qq -e trace=execve -o /dev/null true 2>/dev/null || skip "strace cannot trace here"
  _cfg $'[defaults]\n[project.acme]\ngit_guard = true'
  local log="$BATS_TEST_TMPDIR/he.strace" forks awks
  DEVAGENT_ACTIVE_PROJECT=acme strace -f -qq -e trace=execve,clone,clone3,fork,vfork -o "$log" \
    bash -c 'source "$1"; hook_enabled git_guard' _ "$LIB" || true
  forks=$(grep -cE '(^|[[:space:]])(clone|clone3|fork|vfork)\(' "$log" || true)
  awks=$(grep -cE 'execve\("[^"]*/awk".*\) = 0' "$log" || true)
  [ "$forks" -eq 1 ] && [ "$awks" -eq 1 ] || { echo "forks=$forks awk-execs=$awks"; cat "$log"; false; } >&2
}

@test "hook_active_project: output unchanged pinned, unpinned and with no pointer (#1234)" {
  export DEVAGENT_ACTIVE_PROJECT=acme
  _active beta
  run hook_active_project
  [ "$status" -eq 0 ] && [ "$output" = acme ]
  unset DEVAGENT_ACTIVE_PROJECT
  run hook_active_project
  [ "$status" -eq 0 ] && [ "$output" = beta ]
  rm -f "$DA/state/_active.toml"
  run hook_active_project
  [ "$status" -eq 0 ] && [ -z "$output" ]
}

@test "hook_enabled: trailing newlines in the pin and DA_HOME are stripped, as \$(...) did (#1234)" {
  _cfg $'[defaults]\n[project.acme]\nmyguard = true'
  export DEVAGENT_ACTIVE_PROJECT=$'acme\n\n'
  run hook_enabled myguard
  [ "$status" -eq 0 ] || { echo "a pin with trailing newlines lost its [project.acme] override" >&2; false; }
  run hook_active_project
  [ "$output" = acme ]
  unset DEVAGENT_ACTIVE_PROJECT
  _cfg $'[defaults]\nmyguard = true'
  export DA_HOME="$DA"$'\n'
  run hook_enabled myguard
  [ "$status" -eq 0 ] || { echo "a DA_HOME with a trailing newline lost the config" >&2; false; }
}

@test "hook_active_project: a pin of only newlines stays pinned and defaults-only, as \$(...) did (#1234)" {
  _cfg $'[defaults]\n[project.beta]\nmyguard = true'
  _active beta
  export DEVAGENT_ACTIVE_PROJECT=$'\n'
  run hook_active_project
  [ "$status" -eq 0 ] && [ -z "$output" ] || { echo "a newline-only pin fell through to the pointer: '$output'" >&2; false; }
  run hook_enabled myguard
  [ "$status" -ne 0 ] || { echo "a newline-only pin picked up the pointer's [project.beta] override" >&2; false; }
}

# --- #950: path containment (spec 8.1 "Path containment") ---

# _norm_is <input> <expected> - one pin of the string normalizer's output.
_norm_is() {
  local got
  got="$(hook_path_norm "$1" 2>/dev/null || true)"
  [ "$got" = "$2" ] || { echo "hook_path_norm '$1' gave '$got', want '$2'" >&2; return 1; }
}

@test "hook_path_norm: pinned output for each spelling (#950)" {
  type hook_path_norm
  _norm_is 'C:\x\proj' c:/x/proj
  _norm_is 'c:\x\proj' c:/x/proj
  _norm_is /c/x/proj c:/x/proj
  _norm_is /C/x/proj c:/x/proj
  _norm_is C:/x/proj c:/x/proj
  _norm_is c:/x/proj/ c:/x/proj
  _norm_is 'C:\x\proj\' c:/x/proj
  _norm_is C:/x/proj/sub/ c:/x/proj/sub
  _norm_is 'c:\x\proj\sub' c:/x/proj/sub
  _norm_is c:/x/Proj c:/x/Proj
  _norm_is c:/x/proj2 c:/x/proj2
  _norm_is /d/x/proj d:/x/proj
  _norm_is /home/u/proj /home/u/proj
  _norm_is /home/u/proj/ /home/u/proj
  _norm_is /c c:/
  _norm_is /c/ c:/
  _norm_is c: c:/
  _norm_is c:/ c:/
  _norm_is C:/ c:/
  _norm_is 'C:\' c:/
  _norm_is / /
  _norm_is // /
  _norm_is '' ''
}

@test "hook_path_under: empty or absent arguments are under nothing (#950)" {
  type hook_path_under
  run hook_path_under c:/x/proj/sub c:/x/proj
  [ "$status" -eq 0 ]
  run hook_path_under '' /home/u/proj
  [ "$status" -eq 1 ]
  run hook_path_under /home/u/proj ''
  [ "$status" -eq 1 ]
  run hook_path_under /home/u/proj
  [ "$status" -eq 1 ]
}

@test "hook_path_under: a drive or POSIX root covers everything under it (#950)" {
  type hook_path_under
  if [ -e q:/ ] || [ -e /q ]; then skip "drive q exists"; fi
  run hook_path_under q:/nx950/a q:/
  [ "$status" -eq 0 ]
  run hook_path_under /q/nx950/a /q
  [ "$status" -eq 0 ]
  run hook_path_under 'Q:\nx950' q:
  [ "$status" -eq 0 ]
  run hook_path_under r:/nx950 q:/
  [ "$status" -eq 1 ]
}

@test "hook_path_under: a /c/ spelling does not walk into the MSYS root (#950)" {
  type hook_path_under
  command -v cygpath >/dev/null 2>&1 || skip "not Git Bash (no cygpath)"
  [ /c/.. -ef / ] || skip "not Git Bash (/c/.. is not the MSYS root)"
  local G
  G="$(cygpath -m / 2>/dev/null || true)"
  [ -n "$G" ]
  run hook_path_under /c/Users c:/
  [ "$status" -eq 0 ]
  run hook_path_under /c/Users "$G"
  [ "$status" -eq 1 ]
}
