#!/usr/bin/env bash
# scripts/scope-hold.sh — hold scope on the split rule or the malformed
# threshold that scope-rules.sh reports now (#1318; spec §13.9).
#   scope-hold.sh <project> <issue> <question-file>
# It gives hold.sh the door's own `reason:` value, because a keep-whole waiver is
# read back from that text. One plain call, because the skill's grant covers no
# command substitution: a compound line would prompt, and stop an unattended run.
# Exit: hold.sh's (0 held, 3 ask, 2 refused, 1, or a trust or quarantine code);
#       2 also for usage
#       4 nothing holds now: the door's lines and its exit are on stderr
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ "$#" -ne 3 ]; then
  printf 'scope-hold.sh: usage: scope-hold.sh <project> <issue> <question-file>\n' >&2
  exit 2
fi
rc=0
out="$("$PLUGIN_ROOT/scripts/scope-rules.sh" "$1" "$2")" || rc=$?
if [ "$rc" -ne 5 ] && [ "$rc" -ne 6 ]; then
  [ -z "$out" ] || printf '%s\n' "$out" >&2
  printf 'scope-hold: nothing to hold: scope-rules.sh exited %s\n' "$rc" >&2
  exit 4
fi
exec "$PLUGIN_ROOT/scripts/hold.sh" "$1" "$2" --step scope \
  --reason "$(sed -n 's/^reason: //p' <<< "$out")" --question-file "$3"
