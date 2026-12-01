# tests/lib/launch-fixture.bash
# Stubs and config builders for /devagent:launch's tests (#1152): tests/launch.bats
# and tests/launch-gitbash.bats. Load AFTER lib/bats-helpers, then call launch_setup.

. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322); census: tests/lib_setup_layers.bats

# launch_setup — a temp DA_HOME, a stub bin first on PATH, and the LOG (stub call
# logs) and FIX (stub answers) directories. Records IS_GIT_BASH from the real uname
# before any stub can answer for it.
launch_setup() {
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) IS_GIT_BASH=1 ;;
    *) IS_GIT_BASH=0 ;;
  esac
  export IS_GIT_BASH
  setup_tmp_devagent_home
  STUBBIN="$BATS_TEST_TMPDIR/stubbin"
  LOG="$BATS_TEST_TMPDIR/log"
  FIX="$BATS_TEST_TMPDIR/fix"
  mkdir -p "$STUBBIN" "$LOG" "$FIX" "$BATS_TEST_TMPDIR/tmp"
  TMPDIR="$BATS_TEST_TMPDIR/tmp"
  PATH="$STUBBIN:$PATH"
  export STUBBIN LOG FIX TMPDIR PATH
}

# stub_hostname <name> — `hostname` prints <name>.
stub_hostname() {
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" %q\n' "$1" > "$STUBBIN/hostname"
  chmod +x "$STUBBIN/hostname"
}

# stub_uname <sysname> — `uname`, `uname -s` and `uname -n` answer for <sysname>.
stub_uname() {
  cat > "$STUBBIN/uname" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  -n) echo stubnode ;;
  *) printf '%s\n' $(printf '%q' "$1") ;;
esac
EOF
  chmod +x "$STUBBIN/uname"
}

# stub_ssh_at <path> [<log-prefix>] — an ssh stand-in at <path>. Each call writes its
# argv[1..] (not $0), NUL-separated, to a fresh mktemp "$LOG/<log-prefix>.XXXXXX"
# (default prefix ssh), so parallel calls never share a log. It answers from
# $FIX/<dest>.out, .err and .rc (default empty, empty, 0), where <dest> is the
# argument before the remote command; with $FIX/<dest>.hang it writes its pid to
# $LOG/hang.pid and sleeps 30 s.
stub_ssh_at() {
  local path="$1" prefix="${2:-ssh}"
  mkdir -p "$(dirname "$path")"
  cat > "$path" <<EOF
#!/usr/bin/env bash
log="\$(mktemp $(printf '%q' "$LOG/$prefix").XXXXXX)"
printf '%s\0' "\$@" > "\$log"
fix=$(printf '%q' "$FIX")
dest="\${@: -2:1}"
if [[ -e "\$fix/\$dest.hang" ]]; then
  echo "\$\$" > $(printf '%q' "$LOG/hang.pid")
  exec sleep 30
fi
[[ -f "\$fix/\$dest.out" ]] && cat "\$fix/\$dest.out"
[[ -f "\$fix/\$dest.err" ]] && cat "\$fix/\$dest.err" >&2
rc=0
[[ -f "\$fix/\$dest.rc" ]] && rc="\$(cat "\$fix/\$dest.rc")"
exit "\$rc"
EOF
  chmod +x "$path"
}

# stub_claude — `claude` logs its argv to mktemp "$LOG/claude.XXXXXX" and answers
# from $FIX/local.out, .err and .rc (default empty, empty, 0).
stub_claude() {
  cat > "$STUBBIN/claude" <<EOF
#!/usr/bin/env bash
log="\$(mktemp $(printf '%q' "$LOG/claude").XXXXXX)"
printf '%s\0' "\$@" > "\$log"
fix=$(printf '%q' "$FIX")
if [[ -e "\$fix/local.hang" ]]; then
  echo "\$\$" > $(printf '%q' "$LOG/hang.pid")
  exec sleep 30
fi
[[ -f "\$fix/local.out" ]] && cat "\$fix/local.out"
[[ -f "\$fix/local.err" ]] && cat "\$fix/local.err" >&2
rc=0
[[ -f "\$fix/local.rc" ]] && rc="\$(cat "\$fix/local.rc")"
exit "\$rc"
EOF
  chmod +x "$STUBBIN/claude"
}

# write_cfg — stdin becomes $DA_HOME/config.toml.
write_cfg() {
  cat > "$DA_HOME/config.toml"
}

# ssh_calls [<log-prefix>] / claude_calls — how many times that stub ran.
ssh_calls() {
  local f n=0
  for f in "$LOG/${1:-ssh}".*; do
    [[ -e "$f" ]] && n=$((n + 1))
  done
  echo "$n"
}

claude_calls() {
  ssh_calls claude
}
