#!/usr/bin/env bats
# bats file_tags=gitbash
# #1199 (AC5): plugin_root and the libraries' self-location are byte-identical
# to today's `cd "$(dirname …)" && pwd` result however the code is reached. The
# reference is always that command, run on the same path in the same cwd (never
# $REPO, register Issue-118). paths.sh derives the root without a subshell only
# from a canonical absolute path (no //, /./, /../, trailing /. or /.., no
# backslash) outside set -P; every other path takes today's line.
# Test names stay ASCII (register Issue-1234).

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
. "$BATS_TEST_DIRNAME/lib/python3-spawn-log.bash"

setup() {
  setup_tmp_devagent_home
  # a probe tree: a copy of scripts/lib, plus a script with the standard first line
  T="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$T/scripts"
  cp -R "$PLUGIN_ROOT/scripts/lib" "$T/scripts/lib"
  T="$(cd "$T" && pwd)"
  cat > "$T/scripts/probe.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
source "$PLUGIN_ROOT/scripts/lib/io.sh"
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
source "$PLUGIN_ROOT/scripts/lib/ci.sh"
printf 'root=%s\n' "$(plugin_root)"
plugin_root_into r; printf 'into=%s\n' "$r"
printf 'trust=%s\nquarantine=%s\n' "$_TRUST_LIB_DIR" "$_QUARANTINE_LIB_DIR"
declare -F upstream_remote_configured >/dev/null && echo upstream=sourced
# today's answers, from the same paths in the same cwd
printf 'ref_root=%s\n' "$(cd "$(dirname "$PLUGIN_ROOT/scripts/lib/paths.sh")/../.." && pwd)"
printf 'ref_trust=%s\n' "$(cd "$(dirname "$PLUGIN_ROOT/scripts/lib/trust.sh")" && pwd)"
printf 'ref_quarantine=%s\n' "$(cd "$(dirname "$PLUGIN_ROOT/scripts/lib/quarantine.sh")" && pwd)"
EOF
  LEGS=0
}

teardown() { teardown_tmp_devagent_home; }

# _probe_ok <cwd> <path>: run the probe from <cwd> as `bash "<path>"` (the path
# is expanded there, so it may name $CLAUDE_PLUGIN_ROOT); each answer equals its
# reference, today's command on the same path in the same cwd
_probe_ok() {
  run --separate-stderr bash -c "cd '$1' && bash \"$2\""
  [ "$status" -eq 0 ] || { echo "[$1 $2] rc=$status stderr=$stderr"; return 1; }
  local -A v=()
  local line
  while IFS= read -r line; do v["${line%%=*}"]="${line#*=}"; done <<< "$output"
  [ -n "${v[root]}" ] && [ "${v[root]}" = "${v[ref_root]}" ] && [ "${v[into]}" = "${v[ref_root]}" ] \
    && [ "${v[trust]}" = "${v[ref_trust]}" ] && [ "${v[quarantine]}" = "${v[ref_quarantine]}" ] \
    && [ "${v[upstream]:-}" = sourced ] || { echo "[$1 $2]"; printf '%s\n' "$output"; return 1; }
  LEGS=$((LEGS + 1))
}

# _src_ok <cwd> <path to paths.sh> [<path to a self-locating library>]: source
# paths.sh (and the library) by that path from <cwd>; plugin_root,
# plugin_root_into and the library's directory equal today's command on the
# same path in the same cwd
_src_ok() {
  run --separate-stderr bash -c "cd '$1' || exit 9
    p='$2' q='${3:-}'
    want=\"\$(cd \"\$(dirname \"\$p\")/../..\" && pwd)\"
    source \"\$p\"
    got=\"\$(plugin_root)\"; plugin_root_into into
    [ -n \"\$want\" ] && [ \"\$got\" = \"\$want\" ] && [ \"\$into\" = \"\$want\" ] || { echo \"root got=\$got into=\$into want=\$want\"; exit 1; }
    if [ -n \"\$q\" ]; then
      wantq=\"\$(cd \"\$(dirname \"\$q\")\" && pwd)\"
      source \"\$(dirname \"\$q\")/io.sh\"; source \"\$q\"
      [ \"\$_STAGING_LIB_DIR\" = \"\$wantq\" ] || { echo \"lib got=\$_STAGING_LIB_DIR want=\$wantq\"; exit 1; }
    fi"
  [ "$status" -eq 0 ] || { echo "[$1 $2 ${3:-}] rc=$status $output $stderr"; return 1; }
  LEGS=$((LEGS + 1))
}

@test "plugin root: output equals cd-and-pwd for absolute, relative, other-cwd, dot-dot, double-slash and symlinked invocations" {
  local other="$BATS_TEST_TMPDIR/elsewhere"
  mkdir -p "$other"
  _probe_ok "$T" "$T/scripts/probe.sh"                       # absolute
  _probe_ok "$T" scripts/probe.sh                            # relative
  _probe_ok "$T/scripts" ./probe.sh                          # relative, ./
  _probe_ok "$other" "$T/scripts/probe.sh"                   # another cwd
  _probe_ok "$other" "../tree/scripts/probe.sh"              # relative from another cwd
  _probe_ok "$T" "$T/scripts/../scripts/probe.sh"            # dot-dot
  _probe_ok "$T" "$T//scripts/probe.sh"                      # double slash (a leading // is UNC in Git Bash)
  if ln -s "$T" "$BATS_TEST_TMPDIR/link" 2>/dev/null && [ -L "$BATS_TEST_TMPDIR/link" ]; then
    _probe_ok "$other" "$BATS_TEST_TMPDIR/link/scripts/probe.sh"   # through a symlink
  else
    _probe_ok "$other" "$T/scripts/probe.sh"                 # no symlinks here (Git Bash noacl): the leg count holds
  fi
  # paths.sh and a self-locating library sourced directly, by forms no script's
  # first line produces (B3)
  _src_ok "$T" "$T/scripts/lib/paths.sh" "$T/scripts/lib/staging.sh"
  _src_ok "$T" scripts/lib/paths.sh scripts/lib/staging.sh
  _src_ok "$T/scripts" ./lib/paths.sh ./lib/staging.sh
  _src_ok "$T" "$T/scripts//lib/paths.sh" "$T/scripts//lib/staging.sh"
  _src_ok "$T" "$T//scripts/lib/paths.sh" "$T//scripts/lib/staging.sh"
  _src_ok "$T" "$T/./scripts/lib/paths.sh" "$T/./scripts/lib/staging.sh"
  _src_ok "$T" "$T/scripts/lib/./paths.sh" "$T/scripts/lib/./staging.sh"
  _src_ok "$T" "$T/scripts/../scripts/lib/paths.sh" "$T/scripts/../scripts/lib/staging.sh"
  _src_ok "$other" "../tree/scripts/lib/paths.sh" "../tree/scripts/lib/staging.sh"
  [ "$LEGS" -eq 17 ] || { echo "legs: $LEGS"; false; }
}

@test "plugin root: Windows C:/ and backslash invocations equal cd-and-pwd" {
  case "$(uname -s)" in
    MINGW*|MSYS*) ;;
    *) skip "Windows-form paths exist only under Git Bash (uname -s: $(uname -s))" ;;
  esac
  local m w
  m="$(cygpath -m "$T")" w="$(cygpath -w "$T")"
  # CLAUDE_PLUGIN_ROOT as Claude Code passes it on Windows, both spellings
  CLAUDE_PLUGIN_ROOT="$m" _probe_ok "$T" '$CLAUDE_PLUGIN_ROOT/scripts/probe.sh'
  CLAUDE_PLUGIN_ROOT="$w" _probe_ok "$T" '$CLAUDE_PLUGIN_ROOT\scripts\probe.sh'
  _probe_ok "$T" "$m/scripts/probe.sh"
  _probe_ok "$T" "$w\\scripts\\probe.sh"
  _src_ok "$T" "$m/scripts/lib/paths.sh" "$m/scripts/lib/staging.sh"
  _src_ok "$T" "$w\\scripts\\lib\\paths.sh" "$w\\scripts\\lib\\staging.sh"
  [ "$LEGS" -eq 6 ] || { echo "legs: $LEGS"; false; }
}

@test "plugin root: an inherited root variable is ignored, and set -P turned on after sourcing takes cd-and-pwd" {
  # #699: no global holds the root, so an inherited one changes nothing
  run --separate-stderr env _DEVAGENT_ROOT_MEMO=/bogus _DEVAGENT_ROOT_MEMO_SRC="$T/scripts/lib/paths.sh" bash -c "
    source '$T/scripts/lib/paths.sh'
    plugin_root; plugin_root_into r; echo \"\$r\""
  [ "$status" -eq 0 ] && [ "$output" = "$T"$'\n'"$T" ] || { echo "$output $stderr"; false; }
  # $- is read at call time: under set -P the answer is the physical cd-and-pwd
  # one (through a symlink where `ln -s` makes one; else the same tree)
  local L="$BATS_TEST_TMPDIR/plink" phys
  if ln -s "$T" "$L" 2>/dev/null && [ -L "$L" ]; then phys="$(cd -P "$L" && pwd)"; else L="$T" phys="$(cd -P "$T" && pwd)"; fi
  run --separate-stderr bash -c "
    source '$L/scripts/lib/paths.sh'
    plugin_root; set -P; plugin_root; plugin_root_into r; echo \"\$r\""
  [ "$status" -eq 0 ] && [ "$output" = "$L"$'\n'"$phys"$'\n'"$phys" ] || { echo "$output $stderr"; false; }
}

@test "devagent_dir_of: equals cd-dirname-pwd for a trailing slash, a plain path and under set -P" {
  # redmr: a trailing / and set -P each took the fast path, which then named a
  # different directory than the command it stands for
  local L="$BATS_TEST_TMPDIR/dlink"
  ln -s "$T" "$L" 2>/dev/null && [ -L "$L" ] || L="$T"
  run --separate-stderr bash -c "
    source '$T/scripts/lib/paths.sh'
    for p in '$T/scripts/lib/' '$T/scripts/lib/staging.sh' '$T/scripts/' '$L/scripts/lib/staging.sh'; do
      devagent_dir_of d \"\$p\"; want=\"\$(cd \"\$(dirname \"\$p\")\" && pwd)\"
      [ \"\$d\" = \"\$want\" ] || { echo \"logical \$p: got=\$d want=\$want\"; exit 1; }
    done
    set -P
    p='$L/scripts/lib/staging.sh'
    devagent_dir_of d \"\$p\"; want=\"\$(cd \"\$(dirname \"\$p\")\" && pwd)\"
    [ \"\$d\" = \"\$want\" ] || { echo \"physical \$p: got=\$d want=\$want\"; exit 1; }
    echo ok"
  [ "$status" -eq 0 ] && [ "$output" = ok ] || { echo "$output $stderr"; false; }
}

@test "plugin root: sourcing a second tree's paths.sh answers that tree" {
  local B="$BATS_TEST_TMPDIR/second"
  mkdir -p "$B/scripts"
  cp -R "$T/scripts/lib" "$B/scripts/lib"
  B="$(cd "$B" && pwd)"
  run --separate-stderr bash -c "
    source '$T/scripts/lib/paths.sh'; plugin_root
    source '$B/scripts/lib/paths.sh'; plugin_root; plugin_root_into r; echo \"\$r\"
    source '$T/scripts/lib/paths.sh'; plugin_root"
  [ "$status" -eq 0 ] && [ "$output" = "$T"$'\n'"$B"$'\n'"$B"$'\n'"$T" ] || { echo "$output $stderr"; false; }
}

@test "plugin root: _config_toml and _state_toml start the same _toml.py path as \$(plugin_root)" {
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  printf 'k = 1\n' > "$DA_HOME/config.toml"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "
    source '$T/scripts/lib/paths.sh'; source '$T/scripts/lib/io.sh'
    source '$T/scripts/lib/config.sh'; source '$T/scripts/lib/state.sh'
    _config_toml validate \"\$DA_HOME/config.toml\"; _state_toml validate \"\$DA_HOME/config.toml\"
    echo \"\$(plugin_root)/scripts/lib/_toml.py\""
  [ "$status" -eq 0 ] || { echo "$output $stderr"; false; }
  [ "$(awk -F'\t' '$1 == "py" {print $2}' "$BATS_TEST_TMPDIR/py.log" | sort -u)" = "$output" ] \
    && [ "$(grep -c '^py' "$BATS_TEST_TMPDIR/py.log")" -eq 2 ] || { echo "want $output"; cat "$BATS_TEST_TMPDIR/py.log"; false; }
  [ "$output" = "$T/scripts/lib/_toml.py" ]
}
