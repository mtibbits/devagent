#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/launch-gitbash.bats — #1152: the Git Bash leg of /devagent:launch. Its tests are
# tagged so the `Git Bash tagged files` check runs them on Windows: the table drawn
# through the native python with stubbed machines (a session name outside cp1252,
# so the UTF-8 output path is exercised), the real Windows OpenSSH default, and
# (#1154) hosts_ssh's arguments reaching a native program unchanged, and (#1155)
# this machine's ask read through the native python. The full
# behaviour is pinned, untagged, in tests/launch.bats and tests/launch-start.bats.
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/launch-fixture'

setup() {
  launch_setup
  LAUNCH="$PLUGIN_ROOT/scripts/launch.sh"
}

teardown() { teardown_tmp_devagent_home; }

@test "gitbash: --list renders through the native python with stubbed machines" {
  write_cfg <<'EOF'
[hosts.lap]
hostname = "lap"
[hosts.nuc]
hostname = "nuc-1"
ssh = "nuc"
[hosts.desk]
hostname = "desk"
ssh = "me@desk"
EOF
  stub_hostname lap
  stub_uname Linux
  stub_ssh_at "$STUBBIN/ssh"
  stub_claude
  local who
  for who in local nuc me@desk; do
    printf '[{"kind":"interactive","status":"busy","name":"\\u0142-%s","cwd":"C:\\\\Users\\\\u\\\\proj\\\\","startedAt":0,"pid":1}]\n' \
      "$who" > "$FIX/$who.out"
  done
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [[ "${lines[0]}" == "  HOST  KIND"* ]]
  [[ "$output" == *"  lap   interactive  busy   "$'\xc5\x82'"-local  "* ]]
  [[ "$output" == *"  nuc   interactive  busy   "$'\xc5\x82'"-nuc  "* ]]
  [[ "$output" == *"  desk  interactive  busy   "$'\xc5\x82'"-me@desk  proj"* ]]
  [[ "$output" != *$'\r'* ]]
  [ "${#lines[@]}" -eq 4 ]
}

@test "gitbash: the real SystemRoot OpenSSH is found" {
  if [[ "$IS_GIT_BASH" != 1 ]]; then
    skip "Git Bash only: the default reads the real SystemRoot"
  fi
  local root="${SYSTEMROOT:-${SystemRoot:-}}"
  [ -n "$root" ]
  local want
  want="$(cygpath -u "$root")/System32/OpenSSH/ssh.exe"
  if [[ ! -f "$want" ]]; then
    skip "runner has no Windows OpenSSH"
  fi
  _DEVAGENT_NO_ENTRY_BEAT=1
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/hosts.sh"
  PATH="${PATH#"$STUBBIN:"}"   # the real uname, not a stub
  # shellcheck disable=SC2034  # read by hosts_ssh_program_resolve
  HOSTS_SSH_PROGRAM_CFG=""
  hosts_ssh_program_resolve
  [ "$HOSTS_SSH_PROGRAM" = "$want" ]
}

# _argv_exe — build a native console program that prints each argument on its own
# line (imPlan U8): PowerShell's Add-Type, else the .NET Framework csc.exe. Prints
# its path; returns 1 when neither can build it.
_argv_exe() {
  local exe="$BATS_TEST_TMPDIR/argv.exe" win src csc
  win="$(cygpath -w "$exe")"
  src='public class P{public static void Main(string[] a){foreach(var s in a)System.Console.WriteLine(s);}}'
  MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' powershell.exe -NoProfile -NonInteractive -Command \
    "Add-Type -OutputType ConsoleApplication -OutputAssembly '$win' -TypeDefinition '$src'" \
    >/dev/null 2>&1 || true
  if [[ ! -f "$exe" ]]; then
    csc="$(cygpath -u "${WINDIR:-C:\\Windows}")/Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    if [[ -f "$csc" ]]; then
      printf '%s\n' "$src" > "$BATS_TEST_TMPDIR/argv.cs"
      MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$csc" -nologo "-out:$win" \
        "$(cygpath -w "$BATS_TEST_TMPDIR/argv.cs")" >/dev/null 2>&1 || true
    fi
  fi
  [[ -f "$exe" ]] || return 1
  printf '%s\n' "$exe"
}

@test "gitbash: hosts_ssh hands /-leading, NAME=/path, --opt=/path and a /-leading command to a native program unchanged" {
  if [[ "$IS_GIT_BASH" != 1 ]]; then
    skip "Git Bash only: MSYS argument conversion happens only there"
  fi
  local exe
  # No skip here: a runner that cannot build the printer would pass this vacuously.
  exe="$(_argv_exe)" || { echo "cannot build a native argv printer (Add-Type and csc.exe both failed)" >&2; false; }
  _DEVAGENT_NO_ENTRY_BEAT=1
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/hosts.sh"
  # shellcheck disable=SC2034  # read by hosts_ssh
  HOSTS_SSH_PROGRAM="$exe"
  local cmd='/usr/bin/env NAME=/p --o=/q'
  run --separate-stderr hosts_ssh 10 /dest/x "$cmd"
  [ "$status" -eq 0 ]
  local -a got want
  mapfile -t got < <(printf '%s\n' "$output" | tr -d '\r')
  want=("${HOSTS_SSH_OPTS[@]}" /dest/x "$cmd")
  [ "${#got[@]}" -eq "${#want[@]}" ]
  local i
  for i in "${!want[@]}"; do
    [ "${got[$i]}" = "${want[$i]}" ] || { echo "arg $i: got '${got[$i]}' want '${want[$i]}'" >&2; false; }
  done
  # born red: the same words, sent without the MSYS variables, are converted, so the
  # program above really sees what Git Bash would have rewritten.
  run --separate-stderr env -u MSYS_NO_PATHCONV -u MSYS2_ARG_CONV_EXCL "$exe" /dest/x "$cmd"
  mapfile -t got < <(printf '%s\n' "$output" | tr -d '\r')
  [ "${got[0]}" != /dest/x ]
}

@test "gitbash: this machine's ask reads its state through the native python; a no-host launch picks it and the start refuses Windows (6)" {
  # #1155 (U2): on windows-2025 the native python reads real /c/… paths here.
  launch_target_setup
  target_project
  cp "$TGT_DA/config.toml" "$DA_HOME/config.toml"
  stub_hostname lap
  stub_uname MINGW64_NT-10.0
  stub_claude_launch
  printf '[pulled]\n"Issue-42" = true\n' > "$DA_HOME/state/devagent.toml"
  tgt_checklist " "
  run --separate-stderr "$LAUNCH" devagent 42 3>&-
  [ "$status" -eq 6 ]
  [ "${lines[0]}" = "launch: local has Issue-42 (pulled); launching there" ]
  [[ "$stderr" == "launch: local runs Windows, "* ]]
  [ "$(bg_calls)" -eq 0 ]
}

@test "gitbash: a platform: windows row is read through the native python and matches this machine; the start then refuses Windows (6)" {
  # #1156: this machine's WBS.md is read by the native python on windows-2025, and
  # its MINGW uname -s maps to windows, so the platform check passes.
  launch_target_setup
  target_project
  cp "$TGT_DA/config.toml" "$DA_HOME/config.toml"
  wbs_row "$TGT_DEVDOC" 'platform: windows'
  stub_hostname lap
  stub_uname MINGW64_NT-10.0
  stub_claude_launch
  printf '[pulled]\n"Issue-42" = true\n' > "$DA_HOME/state/devagent.toml"
  tgt_checklist " "
  run --separate-stderr "$LAUNCH" devagent 42 3>&-
  [ "$status" -eq 6 ]
  [ "${lines[0]}" = "launch: local has Issue-42 (pulled); launching there" ]
  [[ "$stderr" == "launch: local runs Windows, "* ]]
  [ "$(bg_calls)" -eq 0 ]
}
