# suite-timing fixture (#1268): run only through the profiler (suite-timing.sh profile --mem).
# Leaves two double-forked processes behind, both reparented to the watcher:
#   r1 waits for the profiled command (the watcher's child: the top bats) to end, then
#      becomes `sleep 0.3`, so it outlives the command by well under a second;
#   r2 is `sleep 8`, which the watcher ends at its leftover cap.
# argv[0] of each starts st-leak-$ST_FX_TOKEN- (the test file's pkill backstop); every
# fd is closed, so bats never waits on them.

# watched_pid: the ancestor whose parent is the watcher (_suite_timing_watch.py).
watched_pid() {
  local p=$$ q
  while [ "$p" -gt 1 ]; do
    q="$(awk '{ print $4 }' "/proc/$p/stat" 2>/dev/null)" || return 0
    if tr '\0' ' ' <"/proc/$q/cmdline" 2>/dev/null | grep -q '_suite_timing_watch\.py'; then
      echo "$p"; return 0
    fi
    p="$q"
  done
}

@test "leak: two reparented leftovers" {
  local top
  top="$(watched_pid)"
  # shellcheck disable=SC2016  # the bash -c program expands its own $1
  (exec -a "st-leak-$ST_FX_TOKEN-r1" bash -c 'while [ -n "$1" ] && kill -0 "$1" 2>/dev/null; do sleep 0.02; done; exec sleep 0.3' _ "$top" </dev/null >/dev/null 2>&1 3>&- &)
  (bash -c "exec -a st-leak-$ST_FX_TOKEN-r2 sleep 8" </dev/null >/dev/null 2>&1 3>&- &)
}
