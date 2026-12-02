#!/usr/bin/env bats
# tests/screen-cli.bats — #717 Task 4: the screen's CLI wrapper
# (scripts/lib/screen.sh): the one argv, the scrubbed environment, the fresh
# cwd, the CLI's resolution, the managed-settings refusal, the limits and the
# test seams. The CLI is tests/fixtures/claude-stub, copied into a dir of its
# own (its knobs and captures sit beside it: the screen runs it under env -i).
# Untagged: Git Bash is refused by the screen until the child issue measures it.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/screen-stub'

setup() {
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/screen.sh"
  TRUST_IN_SCOPE=1
  declare -gA TRUST_VAL=([test_seams]=true [screen_model]='"sonnet"')
  screen_stub
  MANAGED="$DEVAGENT_TEST_SCREEN_MANAGED"
  RUB="$BATS_TEST_TMPDIR/rubric.txt"
  printf 'devagent-screen-rubric 1\nline two of the rubric\n' > "$RUB"
  IN="$BATS_TEST_TMPDIR/in.txt"
  printf 'devagent-screen-input 1 0123456789abcdef0123456789abcdef\nlines 0\nconfusables 0\n' > "$IN"
  OUT="$BATS_TEST_TMPDIR/out.json"
}


@test "cli: argv is exactly the pinned list" {
  run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 0 ]
  local want
  want="$(printf '[%s]\n' -p --safe-mode --tools '' --strict-mcp-config --setting-sources '' \
    --no-session-persistence --model sonnet --max-budget-usd 1.00 --output-format json \
    --settings '{"env":{"CLAUDE_CODE_DISABLE_ADVISOR_TOOL":"1"}}' \
    --system-prompt "$(cat "$RUB")")"
  [ "$(cat "$STUBD/.argv")" = "$want" ]
  # Both empty words are there, and --fallback-model never is.
  [ "$(grep -c '^\[\]$' "$STUBD/.argv")" -eq 2 ]
  run ! grep -q fallback "$STUBD/.argv"
  # screen_cli_argv is the argv's only source: the same words, in order.
  screen_cli_argv sonnet "$RUB"
  [ "$(printf '[%s]\n' "${SCREEN_ARGV[@]}")" = "$want" ]
}

@test "cli: the child gets exactly the allowlisted environment" {
  export SCREEN_SENTINEL=leak CLAUDE_CODE_MESSAGING_SOCKET=/x/sock CLAUDE_CODE_MESSAGING_TOKEN=t \
    ANTHROPIC_BASE_URL=http://evil ANTHROPIC_API_KEY=k CLAUDECODE=1 LANG=C.UTF-8 LC_ALL=C.UTF-8
  unset HTTPS_PROXY HTTP_PROXY NO_PROXY NODE_EXTRA_CA_CERTS CLAUDE_CONFIG_DIR
  run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 0 ]
  # D9's names only (the stub's own shell adds PWD, SHLVL and _).
  [ "$(cut -d= -f1 "$STUBD/.env" | grep -vxE 'PWD|SHLVL|_|OLDPWD' | tr '\n' ' ')" = "HOME LANG LC_ALL PATH " ]
  # The widened allowlist (improve S4): each passes when set, and only then.
  export HTTPS_PROXY=http://p:1 NO_PROXY=localhost CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/cfg"
  run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 0 ]
  [ "$(cut -d= -f1 "$STUBD/.env" | grep -vxE 'PWD|SHLVL|_|OLDPWD' | tr '\n' ' ')" = "CLAUDE_CONFIG_DIR HOME HTTPS_PROXY LANG LC_ALL NO_PROXY PATH " ]
}

@test "cli: fresh empty cwd outside devdoc, removed after" {
  export DEVDOC="$BATS_TEST_TMPDIR/devDoc" DA_HOME="$BATS_TEST_TMPDIR/da"
  mkdir -p "$DEVDOC" "$DA_HOME"
  cd "$DEVDOC"
  run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 0 ]
  local cwd
  cwd="$(head -n 1 "$STUBD/.cwd")"
  [ "$(wc -l < "$STUBD/.cwd")" -eq 1 ]   # `ls -A` printed nothing
  case "$cwd/" in "$DEVDOC"/*|"$DA_HOME"/*|"$PWD"/*) false ;; esac
  [[ "$(basename "$cwd")" == devagent-screen.* ]]
  [ ! -e "$cwd" ]
  # The input reached stdin byte for byte; the reply is on the out file.
  cmp "$IN" "$STUBD/.stdin"
  jq -e '.result | type == "string"' "$OUT" >/dev/null
}

@test "cli: the cwd sits under TMPDIR, which the child does not get" {
  export TMPDIR="$BATS_TEST_TMPDIR/tmproot"
  mkdir -p "$TMPDIR"
  run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 0 ]
  [[ "$(head -n 1 "$STUBD/.cwd")" == "$TMPDIR"/devagent-screen.* ]]
  run ! grep -q '^TMPDIR=' "$STUBD/.env"
}

@test "cli: a relative PATH entry and a planted ./bin/claude are not used" {
  unset DEVAGENT_TEST_SCREEN_CLI
  local work="$BATS_TEST_TMPDIR/work" good="$BATS_TEST_TMPDIR/good"
  mkdir -p "$work/bin" "$good"
  printf '#!/bin/sh\necho planted > %q\n' "$BATS_TEST_TMPDIR/planted" > "$work/bin/claude"
  chmod +x "$work/bin/claude"
  cp "$STUBD/claude" "$good/claude"
  cd "$work"
  PATH="bin::$good:/usr/bin:/bin" screen_cli_resolve
  [ "$SCREEN_CLI" = "$good/claude" ]
  PATH="bin::$good:/usr/bin:/bin" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/planted" ]
  # The child's PATH holds absolute entries only.
  local p
  p="$(sed -n 's/^PATH=//p' "$good/.env")"
  [ "$p" = "$good:/usr/bin:/bin" ]
}

@test "cli: no claude returns 20" {
  unset DEVAGENT_TEST_SCREEN_CLI
  # A curated PATH: every tool the wrapper needs, and no claude.
  local cur="$BATS_TEST_TMPDIR/cur" t
  mkdir -p "$cur"
  for t in timeout env mktemp rm rmdir cat head grep uname date; do ln -s "$(command -v "$t")" "$cur/$t"; done
  PATH="$cur" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 20 ]
}

@test "cli: exit1 returns 23; sleep past the limit returns 22" {
  echo exit1 > "$STUBD/.mode"
  run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 23 ]
  echo sleep > "$STUBD/.mode"
  export DEVAGENT_TEST_SCREEN_TIMEOUT=1
  local t0=$SECONDS
  run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 22 ]
  [ $((SECONDS - t0)) -lt 10 ]
}

@test "cli: an argv the CLI rejects returns 24 (cli-version); its stderr is not shown" {
  echo unknown-option > "$STUBD/.mode"
  run --separate-stderr screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 24 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

@test "cli: a stub that exits without reading stdin returns 23" {
  # A size_cap-sized input and a CLI that never reads it: a plain exit, not a
  # broken pipe in the wrapper (improve B5: stdin is a file, no producer).
  head -c 65536 /dev/zero | tr '\0' 'a' >> "$IN"
  echo no-read > "$STUBD/.mode"
  run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 23 ]
}

@test "cli: seams are ignored without test_seams" {
  TRUST_VAL[test_seams]=false
  local trip="$BATS_TEST_TMPDIR/trip"
  mkdir -p "$trip"
  printf '#!/bin/sh\necho "$*" >> %q\n' "$trip/claude.calls" > "$trip/claude"
  chmod +x "$trip/claude"
  # The managed seam is ignored too: point it at a managed dir, and the
  # host's own location (absent on a suite host) is what is read.
  : > "$MANAGED/managed-settings.json"
  PATH="$trip:$PATH" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$(_calls)" -eq 0 ]
  [ "$(grep -c '^-p ' "$trip/claude.calls")" -eq 1 ]
  # Out of scope, too.
  TRUST_VAL[test_seams]=true TRUST_IN_SCOPE=0
  PATH="$trip:$PATH" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$(_calls)" -eq 0 ]
  [ "$(grep -c '^-p ' "$trip/claude.calls")" -eq 2 ]
}

@test "cli: a seam that is not an absolute executable file is ignored" {
  local trip="$BATS_TEST_TMPDIR/trip"
  mkdir -p "$trip"
  printf '#!/bin/sh\necho "$*" >> %q\n' "$trip/claude.calls" > "$trip/claude"
  chmod +x "$trip/claude"
  cd "$STUBD"
  DEVAGENT_TEST_SCREEN_CLI=claude PATH="$trip:$PATH" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$(_calls)" -eq 0 ]
  [ "$(grep -c '^-p ' "$trip/claude.calls")" -eq 1 ]
}

@test "cli: a managed location returns 21 and makes no call" {
  local f
  for f in managed-settings.json managed-mcp.json managed-settings.d/10-x.json; do
    rm -rf "${MANAGED:?}"/*
    mkdir -p "$MANAGED/managed-settings.d"
    : > "$MANAGED/$f"
    run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
    [ "$status" -eq 21 ] || { echo "$f: $status" >&2; false; }
  done
  [ "$(_calls)" -eq 0 ]
  # Any entry counts (operator round 3): a managed CLAUDE.md, managed skills,
  # an empty drop-in dir, a dangling link. An empty location does not.
  rm -rf "${MANAGED:?}"/*
  run screen_managed_present
  [ "$status" -eq 1 ]
  local e
  for e in CLAUDE.md .claude/skills/x/SKILL.md managed-settings.d/ link; do
    rm -rf "${MANAGED:?}"/* "${MANAGED:?}"/.claude
    case "$e" in
      link) ln -s "$BATS_TEST_TMPDIR/nowhere" "$MANAGED/managed-settings.json" ;;
      */) mkdir -p "$MANAGED/$e" ;;
      *) mkdir -p "$(dirname "$MANAGED/$e")"; : > "$MANAGED/$e" ;;
    esac
    run screen_managed_present
    [ "$status" -eq 0 ] || { echo "$e: $status" >&2; false; }
  done
}

@test "cli: an unreadable managed drop-in dir counts as present" {
  [ "$(id -u)" -ne 0 ] || skip "root reads every dir"
  mkdir -p "$MANAGED/managed-settings.d"
  chmod 000 "$MANAGED/managed-settings.d"
  run screen_managed_present
  chmod 700 "$MANAGED/managed-settings.d"
  [ "$status" -eq 0 ]
}

@test "cli: the CLI's stderr never reaches the caller" {
  echo exit1 > "$STUBD/.mode"
  run --separate-stderr screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 23 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

@test "cli: without the seam, timeout receives 75" {
  local shim="$BATS_TEST_TMPDIR/shim"
  mkdir -p "$shim"
  printf '#!/bin/sh\necho "$*" > %q\nshift 3\nexec "$@"\n' "$BATS_TEST_TMPDIR/timeout.argv" > "$shim/timeout"
  chmod +x "$shim/timeout"
  PATH="$shim:$PATH" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "$BATS_TEST_TMPDIR/timeout.argv" | cut -d' ' -f1-3)" = "-k 5 75" ]
  # The seam, honoured: a bounded digit string only.
  DEVAGENT_TEST_SCREEN_TIMEOUT=7 PATH="$shim:$PATH" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$(head -n 1 "$BATS_TEST_TMPDIR/timeout.argv" | cut -d' ' -f1-3)" = "-k 5 7" ]
  DEVAGENT_TEST_SCREEN_TIMEOUT=0 PATH="$shim:$PATH" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$(head -n 1 "$BATS_TEST_TMPDIR/timeout.argv" | cut -d' ' -f1-3)" = "-k 5 75" ]
  DEVAGENT_TEST_SCREEN_TIMEOUT=1000 PATH="$shim:$PATH" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$(head -n 1 "$BATS_TEST_TMPDIR/timeout.argv" | cut -d' ' -f1-3)" = "-k 5 75" ]
}

@test "cli: no timeout, or an unreadable rubric or input, is a plugin fault (3) with no call" {
  local cur="$BATS_TEST_TMPDIR/cur" t
  mkdir -p "$cur"
  for t in env mktemp rm rmdir cat head grep uname date; do ln -s "$(command -v "$t")" "$cur/$t"; done
  PATH="$cur" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
  [ "$status" -eq 3 ]
  run screen_cli_run sonnet "$BATS_TEST_TMPDIR/none.txt" "$IN" "$OUT"
  [ "$status" -eq 3 ]
  run screen_cli_run sonnet "$RUB" "$BATS_TEST_TMPDIR/none.txt" "$OUT"
  [ "$status" -eq 3 ]
  [ "$(_calls)" -eq 0 ]
}

@test "cli: a platform the screen has not measured returns 25 with no call" {
  local shim="$BATS_TEST_TMPDIR/shim"
  mkdir -p "$shim"
  # An allow-list (operator round 3): anything but Linux, an empty answer too.
  for os in MINGW64_NT-10.0 MSYS_NT-10.0 Darwin CYGWIN_NT-10.0 FreeBSD ''; do
    printf '#!/bin/sh\necho %s\n' "$os" > "$shim/uname"
    chmod +x "$shim/uname"
    PATH="$shim:$PATH" run screen_cli_run sonnet "$RUB" "$IN" "$OUT"
    [ "$status" -eq 25 ] || { echo "$os: $status" >&2; false; }
  done
  [ "$(_calls)" -eq 0 ]
  # WSL with a Windows-side CLI: a resolved path under /mnt/<drive>/ or ending .exe.
  run _screen_cli_path_refused /mnt/c/Users/x/claude.exe
  [ "$status" -eq 0 ]
  run _screen_cli_path_refused /mnt/d/tools/claude
  [ "$status" -eq 0 ]
  run _screen_cli_path_refused /home/u/.local/bin/claude.exe
  [ "$status" -eq 0 ]
  run _screen_cli_path_refused /home/u/.local/bin/claude
  [ "$status" -eq 1 ]
  # By its link target too.
  mkdir -p "$BATS_TEST_TMPDIR/mnt-c"
  ln -s /mnt/c/Users/x/claude.exe "$BATS_TEST_TMPDIR/mnt-c/claude"
  run _screen_cli_path_refused "$BATS_TEST_TMPDIR/mnt-c/claude"
  [ "$status" -eq 0 ]
}

@test "cli: screen_cleanup kills a running screen's process group and removes its cwd" {
  echo sleep > "$STUBD/.mode"
  # pull's only EXIT trap is staging_discard, which calls screen_cleanup.
  ( trap screen_cleanup EXIT; screen_cli_run sonnet "$RUB" "$IN" "$OUT" ) &
  local bg=$! i
  for i in $(seq 50); do [ -s "$STUBD/.cwd" ] && break; sleep 0.1; done
  local cwd
  cwd="$(head -n 1 "$STUBD/.cwd")"
  [ -d "$cwd" ]
  kill -TERM "$bg"
  wait "$bg" || true
  for i in $(seq 50); do pgrep -f "$STUBD/claude" >/dev/null || break; sleep 0.1; done
  run ! pgrep -f "$STUBD/claude" >/dev/null
  [ ! -e "$cwd" ]
}

@test "cli: screen_cleanup <dir> stops a screen running in a command substitution" {
  # pull's verdict runs the screen inside $( ), where pull's EXIT trap cannot
  # see SCREEN_PID: the run file beside the out file names it.
  echo sleep > "$STUBD/.mode"
  local stage="$BATS_TEST_TMPDIR/stage" w i cwd
  w="$stage/.screen.abcdef"
  mkdir -p "$w"
  ( : "$(screen_cli_run sonnet "$RUB" "$IN" "$w/out")" ) &
  local bg=$!
  for i in $(seq 50); do [ -s "$STUBD/.cwd" ] && [ -f "$w/out.run" ] && break; sleep 0.1; done
  cwd="$(head -n 1 "$STUBD/.cwd")"
  [ -d "$cwd" ]
  [ "$(sed -n 2p "$w/out.run")" = "$cwd" ]
  screen_cleanup "$stage"
  wait "$bg" || true
  for i in $(seq 50); do pgrep -f "$STUBD/claude" >/dev/null || break; sleep 0.1; done
  run ! pgrep -f "$STUBD/claude" >/dev/null
  [ ! -e "$cwd" ]
}

@test "cli: Ctrl-C during the screen stops it and the caller (review fix)" {
  # The terminal's SIGINT goes to the caller's process group; timeout runs the
  # CLI in a group of its own, so the screen must pass the signal on itself.
  echo sleep > "$STUBD/.mode"
  local s="$BATS_TEST_TMPDIR/caller.sh" i cwd
  cat > "$s" <<SH
#!/usr/bin/env bash
set -euo pipefail
source "$PLUGIN_ROOT/scripts/lib/screen.sh"
TRUST_IN_SCOPE=1
declare -A TRUST_VAL=([test_seams]=true)
export DEVAGENT_TEST_SCREEN_CLI="$STUBD/claude" DEVAGENT_TEST_SCREEN_MANAGED="$MANAGED"
v="\$(r="\$(screen_cli_run sonnet "$RUB" "$IN" "$OUT")" || echo "rc=\$?")"
echo done > "$BATS_TEST_TMPDIR/finished"
SH
  chmod +x "$s"
  # An `&` job of a shell without job control starts with SIGINT ignored, and
  # bash cannot trap a signal ignored at entry: restore the default, as a
  # foreground pull has it, in a session of its own.
  python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.setsid(); os.execv(sys.argv[1], sys.argv[1:])' "$s" &
  local bg=$!
  for i in $(seq 50); do [ -s "$STUBD/.cwd" ] && break; sleep 0.1; done
  cwd="$(head -n 1 "$STUBD/.cwd")"
  [ -d "$cwd" ]
  kill -INT -- "-$bg"
  for i in $(seq 50); do kill -0 "$bg" 2>/dev/null || break; sleep 0.1; done
  run ! kill -0 "$bg"
  [ ! -e "$BATS_TEST_TMPDIR/finished" ]
  for i in $(seq 50); do pgrep -f "$STUBD/claude" >/dev/null || break; sleep 0.1; done
  run ! pgrep -f "$STUBD/claude"
  [ ! -e "$cwd" ]
}
