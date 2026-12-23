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
# `stub_uname ""` prints an empty line for `uname -s` (#1156 reads it as `(unknown)`).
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

# stub_uname_fail — `uname` and `uname -s` exit 1 and print nothing; `uname -n` still
# answers stubnode (#1156).
stub_uname_fail() {
  # shellcheck disable=SC2016  # expanded by the stub, not here
  printf '%s\n' '#!/usr/bin/env bash' 'case "${1:-}" in' '  -n) echo stubnode ;;' \
    '  *) exit 1 ;;' 'esac' > "$STUBBIN/uname"
  chmod +x "$STUBBIN/uname"
}

# stub_ssh_at <path> [<log-prefix>] [<key>] — an ssh stand-in at <path>. Each call
# writes its argv[1..] (not $0), NUL-separated, to a fresh mktemp
# "$LOG/<log-prefix>.XXXXXX" (default prefix ssh), so parallel calls never share a log.
# It answers from $FIX/<key>.out, .err and .rc (default empty, empty, 0), where <key>
# defaults to the argument before the remote command (the dest); with $FIX/<key>.hang
# it writes its pid to $LOG/hang.pid and sleeps 30 s. #1155: when the remote command
# is an ask (it holds `devagent-launch '--ask' `) and any $FIX/<key>.ask.* exists, it
# answers from <key>.ask.{out,err,rc,hang} the same way instead.
stub_ssh_at() {
  # shellcheck disable=SC2016  # expanded by the stub, not here
  local path="$1" prefix="${2:-ssh}" key='"${@: -2:1}"'
  if [[ -n "${3:-}" ]]; then
    key="$(printf '%q' "$3")"
  fi
  mkdir -p "$(dirname "$path")"
  cat > "$path" <<EOF
#!/usr/bin/env bash
log="\$(mktemp $(printf '%q' "$LOG/$prefix").XXXXXX)"
printf '%s\0' "\$@" > "\$log"
fix=$(printf '%q' "$FIX")
dest=$key
if [[ "\${@: -1}" == *"devagent-launch '--ask' "* ]] && compgen -G "\$fix/\$dest.ask.*" >/dev/null; then
  dest="\$dest.ask"
fi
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
  stub_ssh_at "$STUBBIN/claude" claude local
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

# ---- #1154: starting a session ----------------------------------------------
# The target is a second home: TGT_HOME (its ~, holding .claude/plugins) and TGT_DA
# (its devagent home), with the project's source tree at TGT_SRC and devdoc at
# TGT_DEVDOC. launch_target_setup makes them; the stubs below read them.

launch_target_setup() {
  TGT_HOME="$BATS_TEST_TMPDIR/tgt-home"
  TGT_DA="$TGT_HOME/.claude/devagent"
  TGT_SRC="$BATS_TEST_TMPDIR/src/devagent"
  TGT_DEVDOC="$BATS_TEST_TMPDIR/devdoc"
  mkdir -p "$TGT_DA/state" "$TGT_SRC" "$TGT_DEVDOC"
  export TGT_HOME TGT_DA TGT_SRC TGT_DEVDOC
  wbs_row "$TGT_DEVDOC"
}

# wbs_row <devdoc> [<extra meta>] — <devdoc>/WBS.md holds one row naming Issue-42, on
# line 3, with no `platform` unless <extra meta> adds one (#1156). launch_target_setup
# writes the keyless row, so a launch finds its row and prints no warning.
wbs_row() {
  printf '# devagent WBS\n\n- [ ] Issue-42 {issue: Issue-42%s}\n' "${2:+, $2}" > "$1/WBS.md"
}

# stub_ssh_exec <path> — an ssh stand-in that logs its argv as stub_ssh_at does, then
# runs its last argument the way sshd hands it to a login shell: as one string to
# `${STUB_SH:-sh} -c`, with HOME and DA_HOME set to the target's.
stub_ssh_exec() {
  mkdir -p "$(dirname "$1")"
  cat > "$1" <<EOF
#!/usr/bin/env bash
log="\$(mktemp $(printf '%q' "$LOG/ssh").XXXXXX)"
printf '%s\0' "\$@" > "\$log"
exec env HOME="\$TGT_HOME" DA_HOME="\$TGT_DA" "\${STUB_SH:-sh}" -c "\${@: -1}"
EOF
  chmod +x "$1"
}

# stub_claude_launch — `claude` for the start mode. Every call logs its argv to
# $LOG/claude.<n>.argv and its environment to $LOG/claude.<n>.env (both NUL
# separated, n counting from 1). `claude agents …` answers from $FIX/agents.<k>.out
# (and .err, .rc), k counting agents calls from 1 (1 = before the start, 2+ =
# the polls), falling back to the highest k below it that exists. `claude --bg …`
# answers from $FIX/bg.out, .err and .rc.
stub_claude_launch() {
  cat > "$STUBBIN/claude" <<EOF
#!/usr/bin/env bash
log=$(printf '%q' "$LOG") fix=$(printf '%q' "$FIX")
n=\$(( \$(cat "\$log/claude.count" 2>/dev/null || echo 0) + 1 ))
echo "\$n" > "\$log/claude.count"
printf '%s\0' "\$@" > "\$log/claude.\$n.argv"
env -0 > "\$log/claude.\$n.env"
case "\${1:-}" in
  agents)
    k=\$(( \$(cat "\$log/agents.count" 2>/dev/null || echo 0) + 1 ))
    echo "\$k" > "\$log/agents.count"
    while (( k > 1 )) && [[ ! -e "\$fix/agents.\$k.out" ]]; do k=\$((k - 1)); done
    p="\$fix/agents.\$k"
    ;;
  --bg) p="\$fix/bg" ;;
  *) p="\$fix/other" ;;
esac
[[ -f "\$p.out" ]] && cat "\$p.out"
[[ -f "\$p.err" ]] && cat "\$p.err" >&2
rc=0
[[ -f "\$p.rc" ]] && rc="\$(cat "\$p.rc")"
exit "\$rc"
EOF
  chmod +x "$STUBBIN/claude"
}

# bg_calls / agents_calls — how many `claude --bg` / `claude agents` calls ran.
bg_calls() {
  local f n=0
  for f in "$LOG"/claude.*.argv; do
    [[ -e "$f" ]] || continue
    [[ "$(head -c 5 "$f" | tr '\0' ' ')" == "--bg " ]] && n=$((n + 1))
  done
  echo "$n"
}

agents_calls() { cat "$LOG/agents.count" 2>/dev/null || echo 0; }

# target_home <installPath> <version> — the target's installed_plugins.json, naming
# one devagent install.
target_home() {
  mkdir -p "$TGT_HOME/.claude/plugins"
  printf '{"version":2,"plugins":{"devagent@devagent":[{"scope":"user","installPath":"%s","version":"%s"}]}}\n' \
    "$1" "$2" > "$TGT_HOME/.claude/plugins/installed_plugins.json"
}

# target_project [<extra toml>] — the target's config.toml: project devagent with
# source_dir, devdoc_dir and an origin issue source (dir_prefix Issue-). TP_NO_SRC=1
# leaves out source_dir; TP_PREFIX replaces the dir_prefix (written whole: no sed
# on TOML in fixtures, #335).
target_project() {
  local src_line="source_dir = \"$TGT_SRC\""
  [[ -z "${TP_NO_SRC:-}" ]] || src_line=""
  cat > "$TGT_DA/config.toml" <<EOF
[project.devagent]
$src_line
devdoc_dir = "$TGT_DEVDOC"
[project.devagent.issue_source]
backend = "github"
repo = "acme/devagent"
dir_prefix = "${TP_PREFIX:-Issue-}"
${1:-}
EOF
}

# ---- #1155: moved from tests/launch-start.bats, shared with launch-where.bats ----

# tgt_checklist <rev1-cleanup-glyph> [<rev2-cleanup-glyph>|norow] — Issue-42's checklist.
tgt_checklist() {
  mkdir -p "$TGT_DEVDOC/Issue-42"
  {
    printf '# Issue-42\n\n## Revision 1\n\n- [x]  0. pull\n- [%s] 24. cleanup\n' "$1"
    case "${2:-}" in
      "") ;;
      norow) printf '\n## Revision 2\n\n- [ ]  9. implement\n' ;;
      *) printf '\n## Revision 2\n\n- [ ]  9. implement\n- [%s] 24. cleanup\n' "$2" ;;
    esac
    printf '\n## Log\n'
  } > "$TGT_DEVDOC/Issue-42/checklist.md"
}

# tgt_state <line>… — the target's state file for project devagent: these lines.
tgt_state() { printf '%s\n' "$@" > "$TGT_DA/state/devagent.toml"; }

# _timeout_logger — `timeout` logs its first four arguments to $LOG/timeout.XXXXXX,
# then runs the real one.
_timeout_logger() {
  local real
  real="$(command -v timeout)"
  cat > "$STUBBIN/timeout" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1 \$2 \$3 \$4" > "\$(mktemp $(printf '%q' "$LOG")/timeout.XXXXXX)"
exec $(printf '%q' "$real") "\$@"
EOF
  chmod +x "$STUBBIN/timeout"
}

# _fake_install <version> <launch-target body | -> — an install dir at
# $BATS_TEST_TMPDIR/inst/<version>; "-" leaves out launch-target.sh.
_fake_install() {
  local dir="$BATS_TEST_TMPDIR/inst/$1"
  mkdir -p "$dir/scripts"
  [[ "$2" == - ]] || printf '#!/usr/bin/env bash\n%s\n' "$2" > "$dir/scripts/launch-target.sh"
  target_home "$dir" "$1"
  # shellcheck disable=SC2034  # read by the tests
  FAKE="$dir"
}

# ---- #1155: the ask --------------------------------------------------------------

# ask_fix <key> <places-json> <none|open|finished> [<os>] — stub_ssh_at's ask answer
# for <key>: a locator header and the ask's one line. With <os> the line carries
# "os":"<os>" (#1156); without it the line has the shape from before #1156.
ask_fix() {
  local os=""
  [[ $# -lt 4 ]] || os="$(printf ',"os":"%s"' "$4")"
  printf 'devagent-launch v1 9.9.9 /fake\n{"v":1,"mode":"ask","result":"asked","code":0,"reason":"asked","project":"devagent","issue":"Issue-42","places":%s,"checklist":"%s"%s}\n' \
    "$2" "$3" "$os" > "$FIX/$1.ask.out"
}

# start_fix <key> — stub_ssh_at's start answer for <key>: a header and a started line
# for devagent-42 with id new22222.
start_fix() {
  printf 'devagent-launch v1 9.9.9 /fake\n{"v":1,"result":"started","code":0,"reason":"started","project":"devagent","issue":"Issue-42","name":"devagent-42","id":"new22222","first":"/devagent:next devagent --auto","folder":"/s","output":"","detail":"-"}\n' \
    > "$FIX/$1.out"
}
