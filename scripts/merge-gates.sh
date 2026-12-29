#!/usr/bin/env bash
# scripts/merge-gates.sh — #911: list the merge gates of an MR body, as mergemr reads
# them (lib/merge-gates.sh). preship and draftmr run it, so neither re-applies the
# comment and fence rules by eye. Read-only; it resolves no project and no issue.
#
#   usage: merge-gates.sh <mr.md>
#
# Prints one `<line>\t<open|met|waived|unreadable>\t<text>` per gate line, in file order.
# exit 0 read; 1 the file cannot be read; 2 usage; 3 a comment or fence is open at the
# end of the file (the records found are still printed, then one that names its first
# line: `<line>\tunclosed\t<comment|fence>`); 4 no such file.
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
# shellcheck source=/dev/null
. "$DEVAGENT_ROOT/scripts/lib/merge-gates.sh"

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
    echo "usage: merge-gates.sh <mr.md>" >&2
    exit 2
fi
if [ ! -e "$1" ] && [ ! -L "$1" ]; then
    echo "merge-gates: no such file: $1" >&2
    exit 4
fi
rc=0
merge_gates_scan "$1" || rc=$?
case "$rc" in
    0) ;;
    3) echo "merge-gates: unclosed comment or fence in $1" >&2; exit 3 ;;
    *) echo "merge-gates: cannot read $1" >&2; exit 1 ;;
esac
