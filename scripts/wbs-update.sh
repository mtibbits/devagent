#!/usr/bin/env bash
# wbs-update: reconcile WBS leaf glyphs against the issue tracker, then
# against issue checklist truth (#703), then against linked MRs (#704).
#
# For every leaf in <devdoc>/WBS.md that carries `{issue: <id>}` meta, the
# glyph comes from the shared tracker's issue state first and from
# <devdoc>/<id>/checklist.md only where the tracker gives no signal.
#
# Tracker sources. A source is configured when its `backend`, `repo` and
# `dir_prefix` are all set: `issue_source_fork` and `issue_source`. A leaf
# id is read by the rule `wbs init` shares (scripts/lib/wbs-tracker.py
# `parse_leaf`, #792): dir_prefixes are tried longest first (`Issue-Fork-`
# before `Issue-`), and the rest of the id must fit the source's backend
# (GitHub/GitLab: digits; JIRA: digits N read as key `<pk>-N`, pk from
# `jira_keyprefix`, or a key verbatim; any other backend: any rest). A rest
# of the wrong shape falls through to the next shorter dir_prefix; an id
# that fits no configured source is no signal. Each source's backend
# (${DEVAGENT_ISSUE_BACKEND_DIR:-scripts/issue}/<backend>.sh) is asked once
# per run, `state-list <repo>` (spec §9.1), for every issue's class. Cost:
# one call per source per run, ceil(N/100) list pages (GitHub: one
# `gh issue list`); a rate limit fails the call like any other error.
#
# Precedence (scripts/lib/wbs-tracker.py `resolve`, used by reconcile and
# auto-add alike):
#   tracker done          -> `[x]`
#   tracker not_planned   -> `[-]`
#   tracker in_progress   -> `[~]`, but a hand-set `[P]` `[!]` `[?]` is kept
#   tracker open          -> the checklist rule below, except that an
#                            all-done checklist gives `[~]`; with no
#                            checklist signal, a leaf whose status_src is
#                            `tracker` (closed, then reopened) gives `[~]`
#                            unless its glyph is a hand-set `[P]` `[!]` `[?]`
#   tracker other, or no lookup for the source, or no source configured
#                         -> the checklist rule below
#   id not in the list    -> unchanged, reported once
#                            (`<id> not found on <backend> <repo>`)
#
# Checklist rule (checklist_state in scripts/lib/wbs-tracker.py, shared with
# `wbs init --from-tracker`, #706):
#   - the ACTIVE revision has step rows, all `[x]` or `[-]` -> `[x]` (done)
#   - else any step row anywhere `[x]` or `[~]`             -> `[~]` (in progress)
#   - else (step rows, no progress)                         -> `[ ]` (pending)
#   - no checklist, or no step rows                         -> unchanged (no signal)
#
# `[x]` is checklist_current_step's `done` (scripts/lib/checklist.sh, the #74
# rule): the active revision is the rows after the LAST `## Revision` heading,
# or the whole file when there is none, and rows are matched as
# `_checklist_line_re` matches them. A row that only an earlier revision
# carries never blocks `[x]` (#700). The `Active revision:` header line is
# not read; revise.sh never updates it.
#
# One deliberate difference (#700): a final row with no trailing newline is
# counted here, while checklist_current_step's `read` loop drops it. Python's
# line split also breaks on a few control characters bash does not, and the
# whitespace between glyph, number and name is ASCII-only here where bash's
# [[:space:]] also takes Unicode spaces; no checklist carries either.
#
# No signal leaves the leaf's glyph as it is, including a hand-set one,
# because a devbox usually lacks most issues' checklists (#702).
#
# Provenance: whenever a leaf's glyph is resolved, its `status_src` meta is
# set to `tracker` or `checklist`, even when the glyph is unchanged; no
# signal leaves the meta untouched.
#
# Lookup failure never fails the run. A backend that exits 78 (not
# implemented) or 2 (unknown verb), has no script, or whose CLI is not on
# PATH is "no lookup": its leaves use local checklists, noted once per
# source. Any other non-zero exit, or output outside the grammar, aborts the
# tracker phase for the whole run: no leaf is reconciled, one WARNING names
# `--offline`, and the exit status is 0.
#
# MR phase (#704). After the tracker phase and auto-add, issue leaves the
# tracker reports open (open or in_progress) take their linked-MR state.
# An MR links an issue when its title or description carries a closing-
# keyword reference to it, whatever its target branch (scripts/lib/
# mr-link.py). The code backend
# (${DEVAGENT_CODE_BACKEND_DIR:-scripts/code}/<code_source.backend>.sh) is
# asked once per tracker source with open leaves, `issue-mrs <repo>
# <id>...` (spec §9.2, optional), FORK before ORIGIN. A source joins only
# when its tracker lookup succeeded and its backend (github or gitlab) is
# the code backend: discovery is from the issue side, so only MRs on the
# issue's own host are seen, fork and cross-repo MRs included. Cost: GitHub
# ceil(N/50) GraphQL calls plus one per further page of a truncated
# timeline; GitLab one call per open leaf. cleanup.sh (step 24) runs this
# too, so it makes these calls.
#
# Precedence on top of the tracker phase (wbs-tracker.py `mr_effect`):
#   any open MR, else draft, else merged -> `[~]`, `status_src: mr`,
#                                           `mr: open|draft|merged`; a
#                                           hand-set `[P]` `[!]` `[?]`
#                                           keeps its glyph, only `mr:`
#                                           is written
#   none (no MR, or closed unmerged)     -> `mr:` removed; a leaf whose
#                                           status_src is `mr` takes the
#                                           tracker/checklist result, or
#                                           `[ ]` with status_src removed
#                                           when there is none
#   issue done / not_planned / other     -> `mr:` removed
#   a tracker-missing id, or no lookup   -> untouched
# While the tracker only says open, a `status_src: mr` glyph is held: only
# the MR phase moves it (resolve's hold rule), unless the project has no
# code_source.backend.
#
# MR-phase failure never fails the run. No code_source.backend, a backend
# with no script, no CLI on PATH, or `issue-mrs` exiting 78 or 2 is "no
# lookup" (one note). Any other exit, or output outside the grammar, aborts
# the MR phase for the whole run: no glyph, status_src or mr: value it
# would set is written (the tracker phase's result stands), one WARNING,
# exit 0. A per-issue 404 changes only that leaf's report line
# (`<id> not found on <backend> <repo> (MR lookup)`). The tracker phase's
# abort skips the MR phase.
#
# Plus: if the project's active_issue is set and is not yet present in
# the WBS (a leaf is present when it spells the issue exactly, or when the
# rule above (`same_issue`) reads both as the same source's same key, online
# or --offline), append it under a synthetic "Unassigned" top-level node so
# newly-pulled issues auto-appear. Its glyph goes through the same
# precedence (local checklist only when the tracker phase aborted); with no
# signal it is written as `[ ]` with no status_src. An active issue that a
# `<!-- wbs-exclude: ... -->` line names (by the same rule) is not added: one
# `not added` line is printed instead, and update never warns about
# exclusion lines (`wbs init --merge` does; #780). An issue given as the
# second positional, a full id with a directory under devdoc_dir, stands in
# for active_issue (#884).
#
# Reconciliation derives from the tracker and the checklist (the
# authoritative sources), not from state.last_step. Safe to run any time,
# idempotent.
#
# The write is line-local (#701). Unchanged lines (prose, headings,
# comments, fenced blocks), meta formatting, line endings and the
# final-newline state are kept byte for byte. Before the order pass
# below, only a changed glyph character, the `status_src` and `mr` meta,
# and a stale estimate provenance key (`est_src`/`tok_src`, #754) are
# rewritten (set, replaced or removed in place), new nodes are inserted as
# whole lines, and the file is not rewritten when nothing changed.
#
# Estimates (#754; scripts/lib/wbs-estimate.py). Every apply run, flags
# included, reconciles the estimate keys against the ownership record
# WBS-ownership.jsonl beside WBS.md: a devagent-written value the operator
# edited loses its provenance key, an orphan provenance key is reported, path
# entries follow a leaf that gains an issue, entries matching no single node
# are dropped. An unreadable record changes nothing (one line). The auto-add
# carries the active issue's confirmed estimate (`- Estimate (confirmed)` in
# its imPlan.md) through the same write rules, else `est: ?w`; an existing
# leaf is never filled here. The record is saved after WBS.md, in the same
# hold; a failed save exits 4 (WBS.md written, record not).
#
# Then the order pass (#803; wbs-parser.py `write_update`, the same rule as
# `wbs order`): each non-root node's children are sorted by dependency, then
# priority, moving whole blocks with every line's bytes kept, on every run,
# --offline and an aborted tracker phase included. It is kept only when
# `permuted_only` accepts it; else the unordered result is written and
# `wbs update: ordering skipped: <reason>` printed. `[project.<p>.wbs]`
# `order_on_update = false` turns it off and `completed_last = true` puts
# finished siblings last; an invalid value of either warns
# (`... must be true or false, got '<v>'; ordering skipped`), skips the
# order pass and still writes the glyphs (exit 0).
#
# Flags:
#   --if-exists   exit 0 silently when <devdoc>/WBS.md does not exist
#                 (used by cleanup.sh and other auto-call sites)
#   --offline     no tracker or MR lookup and no devDoc sync (#1149);
#                 reconcile from local checklists only, holding MR-set
#                 glyphs. DEVAGENT_WBS_OFFLINE=1 does
#                 the same (cleanup.sh's call cannot take a flag).
#   --skip-state-slot
#                 cleanup's call (#749); the closing issue is still in the
#                 shared slot. The auto-add candidate resolves as before but
#                 skips ONLY the state-slot rung: an explicit arg or env pin
#                 still wins, and otherwise the most recent incomplete
#                 checklist is scanned, exactly the close-time resolution
#                 from before #749 (when the slot was already blank).
#   --sync-devdoc (#1149; passed only by `wbs.sh update`, so step 21 and a
#                 hand-run /devagent:wbs update, never cleanup's call)
#                 before the tracker calls, bring devDoc's origin/<branch> in
#                 through devdoc_sync's no-push mode: a fast-forward or one
#                 `devagent` merge commit, never a push. Gated as cleanup's sync
#                 is, and off under --offline / DEVAGENT_WBS_OFFLINE=1. A sync
#                 that refuses or skips prints one info line; the exit is unchanged.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=lib/paths.sh
source "$SCRIPT_DIR/lib/paths.sh"
# shellcheck source=lib/io.sh
source "$SCRIPT_DIR/lib/io.sh"
# shellcheck source=lib/config.sh
source "$SCRIPT_DIR/lib/config.sh"
# shellcheck source=lib/state.sh
source "$SCRIPT_DIR/lib/state.sh"
# shellcheck source=lib/active.sh
source "$SCRIPT_DIR/lib/active.sh"
# shellcheck source=lib/issue-resolve.sh
source "$SCRIPT_DIR/lib/issue-resolve.sh"   # issue_token_class (#884)
# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/trust.sh"
# shellcheck source=lib/devdoc-repo.sh
source "$SCRIPT_DIR/lib/devdoc-repo.sh"   # #749: the devDoc repository lock
# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/permission.sh"    # #1149: the sync's commit_devdoc gate
# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/quarantine.sh"    # #754: quarantine_marked, for the auto-add's estimate

if_exists=0
offline=0
skip_state_slot=0
sync_devdoc=0
[[ "${DEVAGENT_WBS_OFFLINE:-}" == 1 ]] && offline=1
project_arg=""
issue_arg=""
for arg in "$@"; do
  case "$arg" in
    --if-exists) if_exists=1 ;;
    --offline) offline=1 ;;
    --skip-state-slot) skip_state_slot=1 ;;
    --sync-devdoc) sync_devdoc=1 ;;
    --*) warn "wbs update: ignoring unknown flag '$arg'" ;;
    *)
      if [[ -z "$project_arg" ]]; then
        project_arg="$arg"
      elif [[ -z "$issue_arg" ]]; then
        issue_arg="$arg"   # judged below, once devdoc_dir is known
      else
        warn "wbs update: ignoring extra arg '$arg'"
      fi
      ;;
  esac
done

active_resolve_project_try "$project_arg"
project="$ACTIVE_RESOLVED_PROJECT"
config_is_project "$project" || die "wbs update: unknown project '$project'"
active_guard_scope "wbs update"
devdoc_dir="$(expand_tilde "$(config_get_project_field "$project" devdoc_dir)")"
[[ -n "$devdoc_dir" ]] || die "wbs update: devdoc_dir not configured for $project"
trust_entry_check "wbs-update" "$project"
# #884: step 21 is handed its issue as a full id; it replaces the slot's below.
if [[ -n "$issue_arg" ]] && { ! issue_token_class "$project" "$issue_arg" || [[ "$IRES_CLASS" != full || ! -d "$devdoc_dir/$issue_arg" ]]; }; then
  warn "wbs update: ignoring extra arg '$issue_arg'"
  issue_arg=""
fi

wbs="$devdoc_dir/WBS.md"
if [[ ! -f "$wbs" ]]; then
  if (( if_exists == 1 )); then
    exit 0
  fi
  die "wbs update: $wbs missing; run /devagent:wbs init first"
fi

# #803: the order pass's config. An invalid value never stops the update
# (status at cleanup must not block on a config typo): it warns, once per
# key, and ordering is skipped.
if order_cfg="$(wbs_order_config "$project" 'wbs update' '; ordering skipped')"; then
  read -r -a order_env <<<"$order_cfg"
else
  order_env=(WBS_ORDER=0 WBS_COMPLETED_LAST=0)
fi

parser="$PLUGIN_ROOT/scripts/lib/wbs-parser.py"
[[ -f "$parser" ]] || die "wbs-parser.py not found at $parser"
tracker_lib="$PLUGIN_ROOT/scripts/lib/wbs-tracker.py"
[[ -f "$tracker_lib" ]] || die "wbs-tracker.py not found at $tracker_lib"

if (( skip_state_slot == 1 )); then
  # #749: the resolver in a subshell (an invalid pin dies there, as the
  # unflagged call's $(...) swallows it); a state-slot answer falls through to
  # the scan rung.
  active_issue="$(
    active_resolve_issue_src "$project" "$issue_arg" || exit 0
    if [[ "$ACTIVE_ISSUE_RESOLVED_FROM" == state ]]; then
      active_scan_recent_incomplete "$project" || true
    else
      printf '%s\n' "$ACTIVE_RESOLVED_ISSUE"
    fi
  )" 2>/dev/null || active_issue=""
else
  active_issue="$(active_resolve_issue "$project" "$issue_arg" 2>/dev/null || true)"
fi
if [[ "$active_issue" == "null" || "$active_issue" == '""' ]]; then
  active_issue=""
fi

# --- tracker fetch (#703) ----------------------------------------------------
# Runs only past the scope guard, the --if-exists exit and the parser check.
# Each source hands the Python reconcile WBS_TRK_<S>_* (S = ORIGIN | FORK):
# STATUS off|offline|nolookup|ok|failed, PREFIX, BACKEND, REPO,
# FILE (state-list stdout) and DETAIL (why nolookup / failed). Under
# --offline a configured source is `offline`: no call is made, but the
# source table still reaches the shared codec (#792).
backend_dir="${DEVAGENT_ISSUE_BACKEND_DIR:-$PLUGIN_ROOT/scripts/issue}"
trk_tmp="$(mktemp -d)"
# ONE EXIT trap: the #749 lock (held only around the write below) and the
# fetch temp dir.
trap 'devdoc_lock_release; rm -rf "$trk_tmp"' EXIT
trk_env=()

# --- devDoc sync (#1149) -----------------------------------------------------
# Before the tracker calls and every WBS.md read, so the reconcile edits
# origin's current WBS.md. Its gate is cleanup's (cleanup.sh, the #1148 block
# after the lock release) plus --offline: keep the two alike (devdoc_sync_repo
# already fails outside git). No lock is held here; the sync takes one short
# hold of its own (one attempt), and the EXIT trap above releases it if the run
# is interrupted.
if (( sync_devdoc == 1 && offline == 0 )); then
  if devdoc_sync_repo "$devdoc_dir" \
    && [[ "$(permission_value "$project" commit_devdoc)" == true ]]; then
    # shellcheck source=/dev/null
    source "$SCRIPT_DIR/lib/ci.sh"        # _ci_secs, only when a sync can run
    _ci_secs DEVAGENT_DEVDOC_SYNC_SECS 30
    devdoc_sync "$devdoc_dir" "${active_issue:--}" "$_CI_SECS" no-push \
      || info "wbs update: $DEVDOC_SYNC_LINE"
  fi
fi

_trk_fetch() {
  local S="$1" table="$2"
  local backend repo prefix status=off file="" detail="" sh cli rc err
  backend="$(config_get_project_field "$project" "$table.backend" 2>/dev/null || true)"
  repo="$(config_get_project_field "$project" "$table.repo" 2>/dev/null || true)"
  prefix="$(config_get_project_field "$project" "$table.dir_prefix" 2>/dev/null || true)"
  if [[ -n "$backend" && -n "$repo" && -n "$prefix" ]]; then
    sh="$backend_dir/$backend.sh"
    case "$backend" in
      github) cli=gh ;;
      gitlab|jira) cli=curl ;;  # both state-list paths are REST via curl
      *) cli="" ;;
    esac
    if (( offline )); then
      status=offline  # no call; the source table still reaches the codec
    elif [[ ! -f "$sh" || ! -x "$sh" ]]; then
      status=nolookup detail="no script"
    elif [[ -n "$cli" ]] && ! command -v "$cli" >/dev/null 2>&1; then
      status=nolookup detail="$cli not on PATH"
    else
      file="$trk_tmp/$S.out" err="$trk_tmp/$S.err"
      if DEVAGENT_PROJECT="$project" "$sh" state-list "$repo" >"$file" 2>"$err"; then
        rc=0
      else
        rc=$?
      fi
      case "$rc" in
        0) status=ok ;;
        2|78) status=nolookup detail="exit $rc" ;;
        *)
          status=failed
          detail="exit $rc: $(grep -v '^[[:space:]]*$' "$err" | tail -n 1 | tr -d '\r' || true)"
          ;;
      esac
    fi
  fi
  trk_env+=("WBS_TRK_${S}_STATUS=$status" "WBS_TRK_${S}_PREFIX=$prefix"
            "WBS_TRK_${S}_BACKEND=$backend" "WBS_TRK_${S}_REPO=$repo"
            "WBS_TRK_${S}_FILE=$file"
            "WBS_TRK_${S}_DETAIL=$detail")
}

_trk_fetch ORIGIN issue_source
_trk_fetch FORK issue_source_fork

# --- MR phase setup (#704) ---------------------------------------------------
# WBS_MR_STATUS: off (no code_source.backend), offline (--offline: no call,
# MR-set glyphs held), nolookup (no script, or its CLI is not on PATH; one
# note) or ready. Python never spawns the backend (a Windows python cannot
# run a .sh): a keys pass prints the open keys, bash calls the verb once per
# source, and the apply pass reads WBS_MR_<S>_FILE / _RC / _DETAIL.
code_backend="$(config_get_project_field "$project" code_source.backend 2>/dev/null || true)"
mr_status=off mr_detail="" mr_script=""
if [[ -n "$code_backend" ]]; then
  if (( offline == 1 )); then
    mr_status=offline
  else
    mr_script="${DEVAGENT_CODE_BACKEND_DIR:-$PLUGIN_ROOT/scripts/code}/$code_backend.sh"
    case "$code_backend" in
      github) mr_cli=gh ;;
      gitlab) mr_cli=curl ;;
      *) mr_cli="" ;;
    esac
    if [[ ! -f "$mr_script" || ! -x "$mr_script" ]]; then
      mr_status=nolookup mr_detail="no script"
    elif [[ -n "$mr_cli" ]] && ! command -v "$mr_cli" >/dev/null 2>&1; then
      mr_status=nolookup mr_detail="$mr_cli not on PATH"
    else
      mr_status=ready
    fi
  fi
fi
mr_env=("WBS_MR_STATUS=$mr_status" "WBS_MR_BACKEND=$code_backend"
        "WBS_MR_DETAIL=$mr_detail" "WBS_MR_LIB=$PLUGIN_ROOT/scripts/lib/mr-link.py")

# #754: the auto-add copies no estimate onto a quarantined issue's new leaf;
# decided here, once, by the marker rule.
active_quarantined=0
if [[ -n "$active_issue" ]] && quarantine_marked "$devdoc_dir/$active_issue"; then
  active_quarantined=1
fi

# _reconcile <keys|apply>: the reconcile run. `keys` writes nothing and prints
# only `<S> TAB <repo> TAB <key>` per open key an MR lookup needs; `apply` is
# the run that reports and writes.
_reconcile() {
env ${trk_env[@]+"${trk_env[@]}"} ${mr_env[@]+"${mr_env[@]}"} "${order_env[@]}" \
WBS_MODE="$1" \
WBS_PATH="$wbs" \
PARSER_PATH="$parser" \
WBS_TRACKER_LIB="$tracker_lib" \
WBS_ESTIMATE_LIB="$PLUGIN_ROOT/scripts/lib/wbs-estimate.py" \
WBS_ACTIVE_QUARANTINED="$active_quarantined" \
DEVDOC_DIR="$devdoc_dir" \
ACTIVE_ISSUE="$active_issue" \
WBS_PROJECT="$project" \
python3 <<'PY'
import functools
import importlib.util
import os
import sys
from pathlib import Path

wbs_path     = os.environ["WBS_PATH"]
parser_path  = os.environ["PARSER_PATH"]
devdoc_dir   = Path(os.environ["DEVDOC_DIR"])
active_issue = os.environ.get("ACTIVE_ISSUE", "") or ""
mode         = os.environ.get("WBS_MODE", "apply")
mr_status    = os.environ.get("WBS_MR_STATUS", "off")
mr_backend   = os.environ.get("WBS_MR_BACKEND", "")


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


mod = _load("wbs_parser", parser_path)
trk = _load("wbs_tracker", os.environ["WBS_TRACKER_LIB"])
# #754: the estimate write path (reconcile, the write rules, the record). The
# keys pass loads no record and reads no plan.
est_lib = _load("wbs_estimate", os.environ["WBS_ESTIMATE_LIB"])
record = est_lib.load_record(est_lib.record_path(wbs_path)) if mode == "apply" else None

tree = mod.parse_file(wbs_path, project=os.environ["WBS_PROJECT"])


def say(msg: str) -> None:
    # ASCII only: a cp1252 stderr must not crash the write. The keys pass
    # is silent, so every report line prints once, in the apply pass.
    if mode == "keys":
        return
    print(msg.encode("ascii", "replace").decode("ascii"), file=sys.stderr)


@functools.lru_cache(maxsize=None)
def checklist_state(issue_id: str) -> "str | None":
    # The checklist rule (see header) lives in wbs-tracker.py, shared with
    # `wbs init --from-tracker` (#706).
    return trk.checklist_state(devdoc_dir, issue_id)


# --- tracker sources ---------------------------------------------------------
sources = []
# Origin first, as wbs-import.py lists them: parse_leaf keeps input order
# between equal dir_prefixes, so both callers read such a leaf alike.
for S in ("ORIGIN", "FORK"):
    env = {k: os.environ.get(f"WBS_TRK_{S}_{k}", "") for k in
           ("STATUS", "PREFIX", "BACKEND", "REPO", "FILE", "DETAIL")}
    if env["STATUS"] in ("", "off"):
        continue
    env["S"] = S
    # the shared codec's keys (wbs-tracker.py `parse_leaf`, #792)
    env["prefix"], env["backend"] = env["PREFIX"], env["BACKEND"]
    env["keyprefix"] = (trk.jira_keyprefix(os.environ, env["REPO"])
                        if env["BACKEND"] == "jira" else "")
    sources.append(env)
# Longest dir_prefix first, for the order of the notes and the abort below
# only: parse_leaf orders sources itself. The sort is stable, so equal
# prefixes keep the origin first.
sources.sort(key=lambda src: len(src["PREFIX"]), reverse=True)
# --offline: the source table is built from config alone; no class is known
offline = any(src["STATUS"] == "offline" for src in sources)

aborted = None  # (source, detail) of the first failed source
for src in sources:
    if src["STATUS"] == "nolookup":
        say(f"wbs update: {src['BACKEND']} has no state-list ({src['DETAIL']}); "
            f"{src['PREFIX']} leaves use local checklists")
for src in sources:
    if src["STATUS"] == "failed":
        aborted = aborted or (src, src["DETAIL"])
    elif src["STATUS"] == "ok":
        try:
            text = Path(src["FILE"]).read_bytes().decode("utf-8", "replace")
            src["classes"] = trk.parse_state_list(text)
        except ValueError as e:
            aborted = aborted or (src, str(e))
if aborted:
    src, detail = aborted
    say(f"wbs update: WARNING: tracker lookup failed for {src['BACKEND']} {src['REPO']} "
        f"({detail}); no glyph changed. Run 'wbs update --offline' (or set "
        f"DEVAGENT_WBS_OFFLINE=1) to reconcile from local checklists only.")


@functools.lru_cache(maxsize=None)
def leaf_hit(iid: str):
    """trk.parse_leaf over the config-built sources, memoised per id."""
    return trk.parse_leaf(sources, iid)


@functools.lru_cache(maxsize=None)
def leaf_lookup(iid: str):
    """(class, source, key) for a leaf id; class is a state-list class or
    none / missing / unmatched, source the tracker source the shared codec
    reads the id in (wbs-tracker.py `parse_leaf`, #792; None when it names
    none). Memoised, so `not found` prints once per id."""
    if not sources or offline:
        return ("none", None, None)  # no tracker, or --offline: the checklist rule
    hit = leaf_hit(iid)
    if hit is None:
        return ("unmatched", None, None)
    src, key = hit
    if src["STATUS"] != "ok":
        return ("none", src, key)  # no lookup for this source
    cls = src["classes"].get(key)
    if cls is None:
        say(f"wbs update: {iid} not found on {src['BACKEND']} {src['REPO']}; glyph unchanged")
        return ("missing", src, key)
    return (cls, src, key)


def leaf_class(iid: str) -> str:
    """The tracker class for a leaf id, or none / missing / unmatched."""
    return leaf_lookup(iid)[0]


def resolve_leaf(iid: str, cls: str, glyph: str, cur_src):
    """trk.resolve for a leaf; the checklist is read only where it counts.
    An MR-set glyph is held unless the project has no code backend (#704)."""
    local = checklist_state(iid) if cls in ("open", "other", "none") else None
    return trk.resolve(glyph, cls, local, cur_src, mr_hold=(mr_status != "off"))


def visit(node, fn):
    fn(node)
    for child in node.get("children", []):
        visit(child, fn)


def reconcile(node):
    if node.get("children"):
        return  # not a leaf; parent glyphs aren't tracker/checklist-derived
    meta = node.get("meta", {})
    iid = meta.get("issue")
    if not iid:
        return
    got = resolve_leaf(iid, leaf_class(iid), node["glyph"], meta.get("status_src"))
    if got is None:
        return  # no signal: leave glyph and meta as set (#702)
    node["glyph"], meta["status_src"] = got
    node["state"] = mod.STATE_GLYPHS.get(node["glyph"], "pending")


if not aborted and mode == "apply":  # the keys pass needs only the leaf ids
    for top in tree["children"]:
        visit(top, reconcile)


# Auto-add active_issue under "Unassigned" if not already in WBS anywhere.
def names_issue(iid, issue) -> bool:
    """A leaf id names the issue when it spells it exactly, or when the
    shared codec reads both as the same source's same key (#792). The
    source table is built from config alone, so this holds online, under
    --offline and on an aborted tracker phase."""
    return trk.same_issue(sources, iid, issue, resolve=leaf_hit)


def find_issue_node(node, issue):
    if names_issue(node.get("meta", {}).get("issue"), issue):
        return node
    for k in node.get("children", []):
        r = find_issue_node(k, issue)
        if r is not None:
            return r
    return None


copied = []  # the issue whose auto-added leaf took estimate keys this run


def copy_confirmed(node) -> None:
    """#754: the auto-added leaf carries the plan's confirmed estimate, by the
    write rules (`apply`). It keeps `est: ?w` and gets no record entry when
    the issue is quarantined, the record is unreadable, there is no issue
    dir or imPlan.md, or the plan has no confirmed estimate; an unreadable
    plan or estimate line says so in one line."""
    if os.environ.get("WBS_ACTIVE_QUARANTINED") == "1" or record.status == "unreadable":
        return
    plan = devdoc_dir / active_issue / "imPlan.md"
    if not os.path.lexists(plan):
        return
    rc, values, lines = est_lib.decide_plan(plan, active_issue)
    if rc != est_lib.EXIT_COPY:
        if rc != 0:
            # The auto-add never fills an existing leaf, so a re-run of wbs
            # update would not copy: the remedy is the step-7 entry point.
            rerun = (f"bash {est_lib.PLUGIN_ROOT}/scripts/wbs-estimate.sh confirm "
                     f"{os.environ['WBS_PROJECT']} {active_issue}")
            for line in lines:
                say(f"wbs update: {line.removesuffix(' and re-run')}; the new leaf keeps est: ?w; "
                    f"once the line reads, copy it with: {rerun}")
        return
    for line in est_lib.apply(node, record, ("issue", active_issue), values, "confirmed"):
        say(f"wbs update: {line}")
    copied.append(active_issue)


if active_issue:
    found = None
    for top in tree["children"]:
        found = find_issue_node(top, active_issue)
        if found is not None:
            break
    # #780: a wbs-exclude line (wbs-parser.py) keeps the active issue out
    excluded_at = None
    if found is None:
        excluded_at = next((ln for ln, x in tree["exclusions"] if names_issue(x, active_issue)), None)
    if excluded_at is not None:
        say(f"wbs update: {active_issue} is listed in a wbs-exclude line (line {excluded_at}); "
            "not added. Remove it from every wbs-exclude line that lists it to track it in the WBS.")
    elif found is None:
        cls = "none" if aborted else leaf_class(active_issue)
        got = resolve_leaf(active_issue, cls, " ", None)
        # A new leaf has no prior glyph to keep, so no signal means pending
        # (render would also fall back to `[ ]`).
        new_glyph, new_src = (" ", None) if got is None else got
        added = est_lib.add_unassigned_leaf(
            tree, active_issue, {"issue": active_issue, "est": "?w"}, new_glyph)
        if mode == "apply":
            copy_confirmed(added)
        if new_src is not None:
            added["meta"]["status_src"] = new_src

# --- MR phase (#704) ---------------------------------------------------------
# Over every issue leaf of the final tree, only when the tracker phase did
# not abort. Effects are collected first and applied only when every lookup
# succeeded and parsed; otherwise none is (one WARNING, exit 0).
mr_leaves = []


def collect(node):
    if not node.get("children") and node.get("meta", {}).get("issue"):
        mr_leaves.append(node)


for top in tree["children"]:
    visit(top, collect)


def mr_eligible(src) -> bool:
    """Issue-side discovery only sees MRs on the issue's own host."""
    return (src is not None and src["STATUS"] == "ok"
            and src["BACKEND"] in ("github", "gitlab") and src["BACKEND"] == mr_backend)


def open_keys() -> dict:
    """Source letter -> (source, sorted unique open keys) for an MR lookup."""
    out: dict = {}
    for node in mr_leaves:
        cls, src, key = leaf_lookup(node["meta"]["issue"])
        if cls in ("open", "in_progress") and mr_eligible(src):
            out.setdefault(src["S"], (src, set()))[1].add(key)
    return {S: (src, sorted(keys, key=int)) for S, (src, keys) in out.items()}


if mode == "keys":
    if not aborted and mr_status == "ready":
        keyed = open_keys()
        for S in ("FORK", "ORIGIN"):
            src, keys = keyed.get(S, (None, []))
            for key in keys:
                print(f"{S}\t{src['REPO']}\t{key}")
    sys.exit(0)

if not aborted and mr_status != "offline":
    mr_lib = _load("mr_link", os.environ["WBS_MR_LIB"])
    results: dict = {}       # source letter -> {key: state}
    mr_abort = None          # (backend repo, detail)
    noted = False

    def no_lookup_note(detail):
        global noted
        if not noted:
            say(f"wbs update: {mr_backend} has no issue-mrs ({detail}); MR state not read")
            noted = True

    if mr_status == "off":
        if any("mr" in n["meta"] or n["meta"].get("status_src") == "mr" for n in mr_leaves):
            say("wbs update: no code_source.backend; MR state not read")
    elif mr_status == "nolookup":
        no_lookup_note(os.environ.get("WBS_MR_DETAIL", ""))
    else:
        if os.environ.get("WBS_MR_ABORT") == "keys":
            mr_abort = (mr_backend, "the key pass failed")
        for S, (src, keys) in open_keys().items() if not mr_abort else ():
            if not keys:
                continue
            where = f"{mr_backend} {src['REPO']}"
            rc = os.environ.get(f"WBS_MR_{S}_RC", "")
            detail = os.environ.get(f"WBS_MR_{S}_DETAIL", "")
            if rc in ("2", "78"):
                no_lookup_note(f"exit {rc}")
                continue
            if rc != "0":
                if rc:  # a source after the first failing one is not called
                    mr_abort = mr_abort or (where, f"exit {rc}: {detail}" if detail else f"exit {rc}")
                continue
            try:
                text = Path(os.environ[f"WBS_MR_{S}_FILE"]).read_bytes().decode("utf-8", "replace")
                results[S] = mr_lib.parse_issue_mrs(text, keys)
            except (KeyError, OSError, ValueError) as e:
                mr_abort = mr_abort or (where, str(e))

    if mr_abort:
        say(f"wbs update: WARNING: MR lookup failed for {mr_abort[0]} ({mr_abort[1]}); "
            "no mr: value or MR glyph changed (they may be stale).")
    else:
        pending = []
        reported = set()
        for node in mr_leaves:
            meta = node["meta"]
            iid = meta["issue"]
            cls, src, key = leaf_lookup(iid)
            mr = results.get(src["S"], {}).get(key) if src is not None else None
            if mr == "missing" and iid not in reported:
                reported.add(iid)
                say(f"wbs update: {iid} not found on {mr_backend} {src['REPO']} (MR lookup); "
                    "leaf unchanged")
            cur_src = meta.get("status_src")
            local = checklist_state(iid) if cls == "open" else None
            eff = trk.mr_effect(node["glyph"], cur_src, cls, local, mr)
            if eff is not None and eff != (node["glyph"], cur_src, meta.get("mr")):
                pending.append((node, eff))
        for node, (glyph, src_val, mr_val) in pending:
            node["glyph"] = glyph
            node["state"] = mod.STATE_GLYPHS.get(glyph, "pending")
            for k, v in (("status_src", src_val), ("mr", mr_val)):
                if v is None:
                    node["meta"].pop(k, None)
                else:
                    node["meta"][k] = v

# #754: reconcile the estimate keys on every run, after every phase that
# changes the tree: stale provenance keys removed in place, orphans reported,
# entries re-keyed and pruned. An unreadable record changes nothing (one line).
for line in est_lib.reconcile(tree, record, prune=True):
    say(f"wbs update: {line}")

try:
    report = mod.write_update(wbs_path, tree, order=os.environ["WBS_ORDER"] == "1",
                              completed_last=os.environ["WBS_COMPLETED_LAST"] == "1",
                              project=os.environ["WBS_PROJECT"])
except OSError as e:
    # #749: write_document's replace still refused after its bounded retry
    # (a reader holding WBS.md), or any other write failure: nothing written.
    say(f"wbs update: cannot write {wbs_path}: {e} - WBS.md was NOT updated "
        "(is it open in another program?); re-run /devagent:wbs update "
        f"{os.environ['WBS_PROJECT']}")
    sys.exit(1)
for line in report:
    say(f"wbs update: {line}")
# #754: the record second, inside the same hold. A failed save says what
# happened: WBS.md written (exit 4; for keys the auto-add just wrote, the
# step-7 entry point re-writes them once reset to ?w) or unchanged (exit 1).
try:
    if record.status != "unreadable":
        record.save()
except Exception as e:  # noqa: BLE001
    try:
        wrote = Path(wbs_path).read_bytes().decode("utf-8") != tree["source_text"]
    except (OSError, UnicodeDecodeError):
        wrote = True
    if wrote and copied:
        say(f"wbs update: WBS.md was written but {record.path} was not ({e}); the estimate keys "
            f"just written for {copied[0]} have no record entry and are operator-owned; fix the "
            f"cause, reset them to ?w, and re-run: bash {est_lib.PLUGIN_ROOT}/scripts/"
            f"wbs-estimate.sh confirm {os.environ['WBS_PROJECT']} {copied[0]}")
    elif wrote:
        say(f"wbs update: WBS.md was written but {record.path} was not ({e}); "
            f"fix the cause and re-run: /devagent:wbs update {os.environ['WBS_PROJECT']}")
    else:
        say(f"wbs update: cannot save {record.path} ({e}); WBS.md is unchanged; "
            f"fix the cause and re-run: /devagent:wbs update {os.environ['WBS_PROJECT']}")
    sys.exit(4 if wrote else 1)
PY
}

if [[ "$mr_status" == ready ]]; then
  if mr_keys="$(_reconcile keys)"; then
    for S in FORK ORIGIN; do
      mr_repo="" mr_ids=()
      while IFS=$'\t' read -r s r k; do
        k="${k%$'\r'}"
        [[ "$s" == "$S" && -n "$k" ]] || continue
        mr_repo="$r" mr_ids+=("$k")
      done <<<"$mr_keys"
      (( ${#mr_ids[@]} > 0 )) || continue
      mr_out="$trk_tmp/mr-$S.out" mr_err="$trk_tmp/mr-$S.err"
      if DEVAGENT_PROJECT="$project" "$mr_script" issue-mrs "$mr_repo" "${mr_ids[@]}" \
           >"$mr_out" 2>"$mr_err"; then
        mr_rc=0
      else
        mr_rc=$?
      fi
      mr_env+=("WBS_MR_${S}_FILE=$mr_out" "WBS_MR_${S}_RC=$mr_rc"
               "WBS_MR_${S}_DETAIL=$(grep -v '^[[:space:]]*$' "$mr_err" | tail -n 1 | tr -d '\r' || true)")
      case "$mr_rc" in
        0|2|78) ;;
        *) break ;;  # the apply pass aborts on this source's rc
      esac
    done
  else
    mr_env+=("WBS_MR_ABORT=keys")
  fi
fi

# #749: only the write is held — every tracker and MR call above ran unheld
# (no network under the devDoc lock). The reconcile re-reads WBS.md inside the
# hold, so it decides from the file as it is now.
devdoc_lock_acquire "$devdoc_dir" "${active_issue:--}" "/devagent:wbs update $project" || exit 1
_reconcile apply
devdoc_lock_release

info "wbs update: reconciled $wbs against the tracker, linked MRs and issue checklists"
