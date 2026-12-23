#!/usr/bin/env bash
# scripts/lib/hosts.sh — #1152: the [hosts] records, the ssh program and the one
# hardened ssh call. Requires paths.sh sourced first. The rules and messages live in
# scripts/lib/hosts.py; this file only starts processes.
#
#   hosts_resolve <config> <this-hostname>   setter: HOSTS_RECORDS, HOSTS_NAMES[],
#                                            HOSTS_MODES[], HOSTS_DESTS[],
#                                            HOSTS_SSH_PROGRAM_CFG; returns hosts.py's rc
#   hosts_ssh_program_resolve                setter: HOSTS_SSH_PROGRAM
#   hosts_ssh <secs> <dest> <remote-cmd>     returns the bounded ssh call's rc
#   hosts_ssh_start <secs> <dest> <cmd> <out> <err>   the same call in the background;
#                                            setter: HOSTS_SSH_PID (timeout's own pid)
#   hosts_quote <s>                          prints <s> quoted for sh (#1154)
#   hosts_remote_launch_cmd [--ask] <project> <n> <secs>   setter: HOSTS_REMOTE_CMD,
#                                            the locator command for a start (#1154)
#                                            or an ask (#1155)
#
# Setters are called bare, never in $( … ), so the globals they set survive. No other
# code builds an ssh argv, and callers pass only constants as <remote-cmd>, or
# hosts_remote_launch_cmd's quoted words.

[[ -n "${_DEVAGENT_HOSTS_SH:-}" ]] && return 0
_DEVAGENT_HOSTS_SH=1

# The decision text (imPlan Task 2): batch mode, strict host keys that are never
# updated, a bounded connect, no tty. Nothing here relaxes host-key checking.
readonly HOSTS_SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no
  -o CheckHostIP=no -o ConnectTimeout=5 -T)
# The list command. Appending ~/.local/bin keeps any existing claude first,
# and sh -c makes it work under any login shell that reads single quotes.
# shellcheck disable=SC2016,SC2034  # expanded by the remote sh; read by launch.sh
readonly HOSTS_REMOTE_LIST_CMD='sh -c '\''PATH="$PATH:$HOME/.local/bin"; export PATH; exec claude agents --json --all'\'''

# #1154 D2: the locator. It runs on the target under its login shell's `sh -c`,
# finds the installed devagent with the highest version in installed_plugins.json
# (ties: the first), prints the header `devagent-launch v1 <version> <installPath>`
# (`devagent-launch v1 -` when there is none) and runs that install's
# launch-target.sh with its arguments ([--ask] <project> <n> <secs>). No header means python3 is missing; an
# install without launch-target.sh is bash's exit 127.
IFS= read -r -d '' HOSTS_REMOTE_LAUNCH_PROG <<'PROG' || true
PATH="$PATH:$HOME/.local/bin"; export PATH
exec python3 - "$@" <<'PY'
import json, os, re, sys
root = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
try:
    with open(os.path.join(root, "plugins", "installed_plugins.json"), encoding="utf-8") as fh:
        plugins = json.load(fh).get("plugins", {})
except (OSError, ValueError, AttributeError):
    plugins = {}
best = None
for key, entries in (plugins.items() if isinstance(plugins, dict) else []):
    for e in (entries if key.split("@")[0] == "devagent" and isinstance(entries, list) else []):
        if isinstance(e, dict) and isinstance(e.get("installPath"), str):
            v = str(e.get("version", "?"))
            k = tuple(int(x) for x in re.findall(r"[0-9]+", v))
            if best is None or k > best[0]:
                best = (k, v, e["installPath"])
if best is None:
    print("devagent-launch v1 -", flush=True)
    sys.exit(0)
print("devagent-launch v1 " + re.sub(r"[^A-Za-z0-9._+-]", "?", best[1]) + " "
      + re.sub(r"[\x00-\x1f\x7f]", "?", best[2]), flush=True)
os.execvp("bash", ["bash", os.path.join(best[2], "scripts", "launch-target.sh")] + sys.argv[1:])
PY
PROG
readonly HOSTS_REMOTE_LAUNCH_PROG

# hosts_quote <s> — <s> in single quotes, each ' spelled '\'' (any POSIX sh).
hosts_quote() {
  local q="'\\''"
  printf "'%s'" "${1//\'/$q}"
}

# hosts_remote_launch_cmd [--ask] <project> <n> <secs> — setter: HOSTS_REMOTE_CMD,
# the one remote command of a start or an ask: the locator under sh -c, each word
# quoted.
hosts_remote_launch_cmd() {
  local w cmd
  cmd="sh -c $(hosts_quote "$HOSTS_REMOTE_LAUNCH_PROG") devagent-launch"
  for w in "$@"; do
    cmd+=" $(hosts_quote "$w")"
  done
  # shellcheck disable=SC2034  # read by launch.sh
  HOSTS_REMOTE_CMD="$cmd"
}

hosts_resolve() {
  local cfg="$1" me="$2" out tag a b c
  out="$(python3 "$(plugin_root)/scripts/lib/hosts.py" resolve "$cfg" "$me")" || return "$?"
  # shellcheck disable=SC2034  # read by launch.sh
  HOSTS_RECORDS="$out"
  HOSTS_NAMES=()
  HOSTS_MODES=()
  HOSTS_DESTS=()
  HOSTS_SSH_PROGRAM_CFG=""
  while IFS=$'\t' read -r tag a b c; do
    case "$tag" in
      P) HOSTS_SSH_PROGRAM_CFG="$a" ;;
      H) HOSTS_NAMES+=("$a"); HOSTS_MODES+=("$b"); HOSTS_DESTS+=("$c") ;;
    esac
  done <<<"$out"
  return 0
}

hosts_ssh_program_resolve() {
  local sys root conv exe
  if [[ -n "${HOSTS_SSH_PROGRAM_CFG:-}" ]]; then
    HOSTS_SSH_PROGRAM="$HOSTS_SSH_PROGRAM_CFG"
    return 0
  fi
  sys="$(uname -s 2>/dev/null)" || sys=""
  case "$sys" in
    MINGW*|MSYS*|CYGWIN*)
      root="${SYSTEMROOT:-${SystemRoot:-}}"
      if [[ -n "$root" ]]; then
        if command -v cygpath >/dev/null 2>&1; then
          conv="$(cygpath -u "$root" 2>/dev/null)" && [[ -n "$conv" ]] && root="$conv"
        fi
        exe="$root/System32/OpenSSH/ssh.exe"
        if [[ -f "$exe" ]]; then
          HOSTS_SSH_PROGRAM="$exe"
          return 0
        fi
      fi
      ;;
  esac
  HOSTS_SSH_PROGRAM=ssh
}

# _hosts_ssh_argv <secs> <dest> <remote-cmd> — setter: HOSTS_SSH_ARGV, the one ssh
# argv (timeout-bounded). Returns 2 for an empty or dash-led <dest>: a second
# defence (hosts.py already refuses these), so ssh is never handed an option.
_hosts_ssh_argv() {
  [[ -n "$2" && "$2" != -* ]] || return 2
  HOSTS_SSH_ARGV=(timeout -k 2 "$1" "$HOSTS_SSH_PROGRAM" "${HOSTS_SSH_OPTS[@]}" "$2" "$3")
}

hosts_ssh() {
  _hosts_ssh_argv "$1" "$2" "$3" || return 2
  MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "${HOSTS_SSH_ARGV[@]}" </dev/null
}

# hosts_ssh_start <secs> <dest> <remote-cmd> <out-file> <err-file> — the same call in
# the background. Setter: HOSTS_SSH_PID, the pid of timeout itself (not a subshell),
# so a caller's interrupt handler can stop it; timeout passes the signal on to ssh.
hosts_ssh_start() {
  _hosts_ssh_argv "$1" "$2" "$3" || return 2
  MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "${HOSTS_SSH_ARGV[@]}" </dev/null >"$4" 2>"$5" &
  # shellcheck disable=SC2034  # read by launch.sh
  HOSTS_SSH_PID=$!
}
