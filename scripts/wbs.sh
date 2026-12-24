#!/usr/bin/env bash
# /devagent:wbs dispatcher. Routes subcommand to wbs-<sub>.sh.
#
# Project resolution: each subcommand resolves the project via
# active_resolve_project (arg -> env -> global pointer -> single-config).
# The dispatcher itself doesn't resolve; it just routes.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat >&2 <<'EOF'
usage: /devagent:wbs <init|update|order|exclude|show> [project] [args]

  init [--force]                        scaffold <devdoc>/WBS.md from the template
  init --from-tracker [--all | --since <date|issue-id> | --open-only | --epic <issue-id>]
                                        build <devdoc>/WBS.md from the tracker's issue history; with
                                        no range flag and a closed share at or above
                                        auto_import_below_pct, print the survey JSON and
                                        WBS-INIT: choose-range and exit 10, writing nothing;
                                        records its range in a <!-- wbs-scope: ... --> line
  init --merge [--all | --since <date|issue-id> | --open-only | --epic <issue-id>]
                                        add the tracker's issues missing from an existing
                                        <devdoc>/WBS.md under their parent, milestone or
                                        Unparented; existing lines are untouched; ids in a
                                        <!-- wbs-exclude: ... --> line are skipped; with no
                                        range flag, only issues inside that scope and newer
                                        than the newest present per source; above the cap
                                        (cap 50), the survey, WBS-INIT: choose-range, exit 10
  init [--from-tracker] --survey        print the survey JSON only
  update [--offline]                    set issue-leaf glyphs from the tracker, linked MRs, else checklists; add the active issue
                                        (or the issue id given after the project)
                                        unless a wbs-exclude line lists it, then sort each parent's children
                                        (order_on_update = false turns the sort off)
  order [--dry-run]                     sort each parent's children by dependency, then priority
  exclude <issue-id>...                 add the ids to one <!-- wbs-exclude: ... --> line (after the last one,
                                        else at the end); ids already listed are skipped; a bad id writes nothing
  show [--depth N] [--milestone X]      print WBS.md as written (--depth/--milestone: matching nodes);
                                        node parse warnings on stderr
EOF
  exit 2
}

[[ $# -ge 1 ]] || usage
sub="$1"; shift

case "$sub" in
  init)   exec bash "$SCRIPT_DIR/wbs-init.sh"   "$@" ;;
  update) exec bash "$SCRIPT_DIR/wbs-update.sh" --sync-devdoc "$@" ;;
  order)  exec bash "$SCRIPT_DIR/wbs-order.sh"  "$@" ;;
  exclude) exec bash "$SCRIPT_DIR/wbs-exclude.sh" "$@" ;;
  show)   exec bash "$SCRIPT_DIR/wbs-show.sh"   "$@" ;;
  *)      usage ;;
esac
