#!/usr/bin/env bash
#
# /devagent:revise — start a new revision pass after MR feedback.
#
# Usage:  revise.sh [project] [issue [--origin|--fork]] [--no-chain] [--retier <tier>]

set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/state.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/active.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/revision.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/log.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/flags.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/issue-resolve.sh"
# shellcheck source=lib/preship-report.sh
source "$DEVAGENT_ROOT/scripts/lib/preship-report.sh"   # #1240: PRESHIP_RECORD_KEYS

# Private die() preserves the "revise:" message prefix; defined after the sources so
# it shadows io.sh's die (state.sh's internal die calls then carry this prefix too).
die() {
  printf 'revise: %s\n' "$*" >&2
  exit 1
}

# #97: state read/write now goes through lib/state.sh (state_get / state_set /
# state_set_int). The private section-ignorant helpers that appended a not-found key
# at EOF — corrupting the [parked] table — have been removed.

# Parse argv
PROJECT=""
ISSUE=""
NO_CHAIN=0
RETIER=""
expect_retier=0
ISSUE_FLAG=""
prev=""
_revise_usage() {
  printf 'revise: usage: revise.sh [project] [issue [--origin|--fork]] [--no-chain] [--retier <tier>]\n' >&2
  exit 2
}
for arg in "$@"; do
  if [[ "$expect_retier" -eq 1 ]]; then
    # An explicit empty value must not silently degrade to a genuine revise.
    [[ -n "$arg" ]] || die "--retier requires a tier name"
    RETIER="$arg"
    expect_retier=0
    prev=""
    continue
  fi
  case "$arg" in
    --retier)   expect_retier=1; prev="" ;;
    --no-chain) NO_CHAIN=1; prev="" ;;
    --origin|--fork)
      # #1098: a source flag belongs to the issue positional just before it.
      [[ "$prev" == issue && -z "$ISSUE_FLAG" ]] || _revise_usage
      ISSUE_FLAG="$arg"; prev="" ;;
    --*) _revise_usage ;;
    *)
      prev=""
      if [[ -z "$PROJECT" ]]; then
        PROJECT="$arg"
      elif [[ -z "$ISSUE" ]]; then
        ISSUE="$arg"; prev=issue
      fi
      ;;
  esac
done
[[ "$expect_retier" -eq 0 ]] || die "--retier requires a tier name"
# #124: route the bare-invocation default through the active-project chain
# (arg → DEVAGENT_ACTIVE_PROJECT → global _active.toml → single configured project)
# instead of the literal string 'default', matching next.sh / statusreport.sh / wbs.
# #572: _try form; a resolution failure still exits under set -e with the
# engine's own message (re-emitted), byte-compatible with the old $() die-through.
active_resolve_project_try "$PROJECT"
PROJECT="$ACTIVE_RESOLVED_PROJECT"
trust_entry_check "revise" "$PROJECT"
issue_resolve_or_exit "revise" "$PROJECT" "" "$ISSUE" "$ISSUE_FLAG" dir
ISSUE="$IRES_ID"
quarantine_guard "revise" "$PROJECT" "$ISSUE" scan
active_guard_scope revise

# #240: the session's issue (arg → env pin → shared state); reads/writes are
# keyed to it. (Supersedes the #70 arg-vs-state crosscheck: an explicit arg
# IS the issue.)
# #1047: the guard above walked the same tiers, scan included (revise declares
# it acts on a scan pick), so the issue it checked is the issue acted on.
# Resolve again only when it found none (a bad arg still takes the resolver's
# error path) or checked the leftover issue_dir, which sets no QG_ISSUE (#1277).
ISSUE="${QG_ISSUE:-$(active_resolve_issue "$PROJECT" "$ISSUE" 2>/dev/null || true)}"
issue_dir=$(issue_context_dir "$PROJECT" "$ISSUE") \
  || die "no active_issue for project '$PROJECT'"
[[ -n "$issue_dir" ]] || die "issue_dir empty in state for project '$PROJECT'"
[[ -d "$issue_dir" ]] || die "issue dir not found: $issue_dir"
# #963: a new block (or --retier) would move the active block off the held row.
hold_guard revise "$issue_dir"

# #880: a new block over a stuck issue would leave the [!] behind in the older
# block while its [ ] twin in the new block is what the dispatch path runs next.
# Refuse before any write, on both the genuine and --retier paths.
stall="$(checklist_sentinel_stall "$issue_dir")"
if [[ -n "$stall" ]]; then
  die "$ISSUE is stuck: $(checklist_describe_row "$issue_dir/checklist.md" "${stall%%:*}") is marked [!] and $issue_dir/STUCK is present; a new revision block would leave that row behind. Run /devagent:unstuck $PROJECT first, then re-run /devagent:revise. Nothing was changed."
fi

n_cur=$(revision_current "$PROJECT" "$ISSUE")
n_new=$((n_cur + 1))

# #1240: both state writes below clear the preship record (verdict + pin keys).
record_clear=()
for _k in "${PRESHIP_RECORD_KEYS[@]}"; do record_clear+=(str "$_k" ""); done
if [[ -n "$RETIER" ]]; then
  # #537 escalation valve: tier promotion is a REVISION (this script owns
  # both halves — the block append AND the issue-keyed state transaction).
  # No comments.md required: this is a tier change, not MR feedback.
  tier_require_legal "$RETIER"
  old_tier="$(checklist_template_name "$issue_dir/checklist.md")"
  tpl="$(_checklist_template_path "$RETIER" "$PROJECT")"
  [[ -f "$tpl" ]] || die "checklist template not found: $tpl"
  {
    printf '\n## Revision %s\n\n' "$n_new"
    # the new tier's Revision-1 rows, excluding the PRE-DRAFT / flag-driven steps.
    # Keyed by NAME, not number, so a future renumber leaves this untouched (#558).
    # A pending `pull` would re-point next.sh at pull; research (#535) and spike
    # (#536) are flag-driven — their flip lives ONLY in pull.sh's scaffold branch,
    # so copying them would re-point next.sh or silently reset a flagged row to
    # `[-]` on every revision. Re-flag via the documented manual escape hatch.
    awk '/^## Revision 1$/{inrev=1; next} inrev && /^## /{exit}
         inrev && /^- \[/ && $0 !~ /^- \[.\] +[0-9]+\. (pull|research|spike)$/ {print}' "$tpl" \
      | checklist_filter_mergetoall "$PROJECT"
  } >> "$issue_dir/checklist.md"
  sed -i "s/^Template: .*/Template: ${RETIER}/" "$issue_dir/checklist.md"
  # #414 shape: revision bump + step-pointer reset in ONE issue-keyed
  # transaction; pending_comments_file deliberately untouched (no comments).
  # #885: verified_head/preship_pin_head reset too — see the comment below (#1125: and verified_by).
  state_ctx_set_many "$PROJECT" "$ISSUE" int revision "$n_new" int last_step 0 str last_step_name "" \
    str verified_head "" str preship_pin_head "" str verified_by "" "${record_clear[@]}"
  log_append "$issue_dir" revise "retier: ${old_tier:-unknown} → ${RETIER} (revision $n_new)"
  printf 'revise: retier %s → %s (revision %s)\n' "${old_tier:-unknown}" "$RETIER" "$n_new"
else
  prev_rdir=$(revision_dir "$issue_dir" "$n_cur")
  prev_comments="$prev_rdir/comments.md"

  if [[ ! -f "$prev_comments" ]]; then
    die "missing $prev_comments — run /devagent:comments first"
  fi

  new_rdir=$(revision_dir "$issue_dir" "$n_new")
  mkdir -p "$new_rdir"

  revision_block_text "$n_new" "$PROJECT" >>"$issue_dir/checklist.md"

  # #96: int + str in one transaction (#240: issue-keyed, mirror inside the lock).
  # #414: also RESET last_step/last_step_name — the new '## Revision N' block has
  # every step [ ], so a step pointer inherited from the prior revision (e.g.
  # last_step_name=ship) makes doctor's #329 step-coherence check false-FAIL (state
  # names a step the active block shows unmarked). Empty name ⇒ doctor skips the
  # check; the checklist is authoritative for resumption (next reads the glyphs).
  # #885: also forget verified_head and the preship pin — the revision changes the
  # branch, so mergemr must report rule 10 (no verified head; run preship), not a
  # misleading rule 11 (the new head "was not verified" against a stale record).
  # #1125: verified_by (forward's mark, read by mergemr rule 17) goes with it.
  # #1240: the preship verdict record and the four pin keys go with them.
  state_ctx_set_many "$PROJECT" "$ISSUE" int revision "$n_new" str pending_comments_file "$prev_comments" int last_step 0 str last_step_name "" \
    str verified_head "" str preship_pin_head "" str verified_by "" "${record_clear[@]}"

  k=$(grep -c '^### @' "$prev_comments" || true)
  # #75: route through log_append so the entry lands inside the `## Log` section,
  # not at EOF after the just-appended `## Revision N` block.
  log_append "$issue_dir" revise "revision $n_new started, $k comments to address"

  printf 'revise: advanced to revision %s (%s comments pending)\n' "$n_new" "$k"
fi

# Shared chain tail — both paths dispatch identically (#537 quality: the
# retier branch initially forked this block and dropped the exec branch).
if [[ "$NO_CHAIN" -eq 0 ]]; then
  chain_cmd="${DEVAGENT_CHAIN_CMD:-/devagent:next}"
  if [[ -x "$chain_cmd" ]]; then
    "$chain_cmd" /devagent:next
  elif [[ "$chain_cmd" == "/devagent:next" ]]; then
    # #578: bake the RESOLVED project into the continuation - same class as
    # next.sh. A continuation emitted without its scoping argument re-resolves
    # GLOBAL state at fire time, so a concurrent session pointer hijacks the
    # chain (pothole Issue-559). revise is the entry point to a whole revision
    # pass and its hop 1 is pointer-resolved, which made it the remaining
    # pointer-first entry into that path.
    issue_scope_words "$PROJECT" "$ISSUE"   # #884: and the issue, for the same reason
    printf 'CHAIN: %s %s\n' "$chain_cmd" "$IRES_SCOPE"
  else
    # A custom DEVAGENT_CHAIN_CMD is an operator string whose grammar this
    # script does not control - emit it verbatim rather than assuming it
    # accepts a trailing project.
    printf 'CHAIN: %s\n' "$chain_cmd"
  fi
fi
