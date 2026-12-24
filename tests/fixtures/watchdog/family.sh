#!/usr/bin/env bash
# tests/fixtures/watchdog/family.sh <dir> <word>... — #973: a run that leaves
# processes behind. Each process it starts writes its PID to <dir>/<name>.pid and
# ends by itself within 120 s.
#
#   child    a plain background child
#   own      a child in its own session
#   orphan   a grandchild whose parent has exited
#   ignore   a child that ignores TERM
#   refork   a child that, on TERM, starts a replacement (<dir>/again.pid) and exits
#   bare     a child started with an empty environment
#   hold     from here on, children keep this script's stdout and stderr
#   echo     print a line on TERM, then exit
#   stay     last: run until <dir>/go exists (at most 120 s)
set -u
dir="$1"; shift
here="${BASH_SOURCE[0]}"
hold=0

# start <name> <command>... — in the background, streams closed unless held.
start() {
  local name="$1"; shift
  if (( hold )); then "$@" < /dev/null 3>&- & else "$@" < /dev/null > /dev/null 2>&1 3>&- & fi
  echo "$!" > "$dir/$name.tmp" && mv "$dir/$name.tmp" "$dir/$name.pid"
}

echo "$$" > "$dir/run.pid"
for word in "$@"; do
  case "$word" in
    child)  start child sleep 120 ;;
    own)    start own setsid sleep 120 ;;
    orphan) ( start orphan sleep 120 ) ;;
    ignore) start ignore bash -c 'trap "" TERM; for i in $(seq 1200); do sleep 0.1; done' ;;
    refork) start refork bash "$here" "$dir" _refork ;;
    bare)   start bare env -i sleep 120 ;;
    hold)   hold=1 ;;
    echo)   trap 'echo "told to stop"; exit 0' TERM ;;
    _refork)
      trap 'sleep 120 & echo "$!" > "$dir/again.pid"; exit 0' TERM
      : > "$dir/ready"
      for _ in $(seq 1200); do sleep 0.1; done ;;
    stay)
      : > "$dir/up"
      for _ in $(seq 1200); do
        [[ ! -e "$dir/go" ]] || exit 0
        sleep 0.1
      done ;;
  esac
done
