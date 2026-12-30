# shellcheck shell=bash
# tests/lib/pothole-run.bash — #1358: read back what one `pothole-pages.sh write` made.
. "${BASH_SOURCE[0]%/*}/hermetic-env.bash"

# _run_id: the run named in write's output, on stdin.
_run_id() { sed -n 's/^run=//p'; }

# _page_codes <run dir>: the pages' codes in order, on one line.
_page_codes() { local f; for f in "$1"/page-*.md; do tail -n 1 "$f" | awk '{print $NF}'; done | paste -sd' ' -; }

# _entry_ids <run dir>: the entries' ids in order, one a line.
_entry_ids() { cat "$1"/page-*.md | sed -n 's/^- \[\([0-9.]*-[0-9a-f]*\)\] .*/\1/p'; }
