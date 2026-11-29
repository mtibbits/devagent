# tests/lib/python3-spawn-log.bash — #664: count python3 spawns.
#
# python3_spawn_log_install <bindir> <logfile>
#   Writes <bindir>/python3, an extensionless bash script that appends ONE line
#   per call to <logfile> — the tag `py`, then each argv element, TAB-joined —
#   and then execs the real interpreter with argv intact. Put <bindir> first on
#   PATH to intercept every `python3 …` (the _config_toml / _state_toml spawns)
#   under Git Bash and Linux alike. The caller owns PATH; this only writes.
#
#   The real python3 is resolved HERE, while the caller's PATH does not yet lead
#   to the shim, and must be an absolute path (register Issue-657: `command -v`
#   can return a relative one, which the shim would exec from the wrong cwd).
#   A <bindir> whose python3 is already the shim is refused: the new shim would
#   exec itself forever.
#
#   One helper for the benchmark and every test that counts spawns (register
#   Issue-565); the older inline copies (cleanup, park-resume-switch, capacity)
#   predate it and are left as they are.
#
# rc 0 written; rc 2 usage, no absolute python3, or the shim already first.
python3_spawn_log_install() {
  local bindir="${1:-}" log="${2:-}" real q_real q_log
  if [ -z "$bindir" ] || [ -z "$log" ]; then
    echo "python3_spawn_log_install: <bindir> <logfile> required" >&2
    return 2
  fi
  real="$(command -v python3 2>/dev/null)" || real=""
  case "$real" in
    /*) : ;;
    *) echo "python3_spawn_log_install: python3 resolves to '${real}', not an absolute path" >&2
       return 2 ;;
  esac
  if [ -e "$bindir/python3" ] && [ "$real" -ef "$bindir/python3" ]; then
    echo "python3_spawn_log_install: python3 on PATH is already the shim at $bindir/python3" >&2
    return 2
  fi
  mkdir -p "$bindir" || return 2
  : >> "$log" || return 2
  printf -v q_real '%q' "$real"
  printf -v q_log '%q' "$log"
  cat > "$bindir/python3" <<EOF
#!/usr/bin/env bash
{ printf 'py'; for _a in "\$@"; do printf '\t%s' "\$_a"; done; printf '\n'; } >> $q_log
exec $q_real "\$@"
EOF
  chmod +x "$bindir/python3"
}
