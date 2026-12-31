#!/usr/bin/env bash
# scripts/preship-evidence.sh — mechanism 2/3 (#359; design: Issue-333/designs/
# m2m3-preship-evidence.md, normative). core-preship's verification #4: cross-check
# mr.md's ## Evidence block against the generated suite-count artifact + git, so a
# hand-written wrong number (#120/#85/#284) or an mr.md stale against post-draftmr
# fixes can't ship. The COMPARED TREE is the resolved issue's worktree_path when
# recorded, else source_dir (active_tree_resolve, #571) — the same tree run-suite
# measures when both resolve the same issue — and
# the artifact's tree: stamp is cross-checked against it, so the artifact and its
# checker cannot agree with each other while both disagreeing with reality.
# A tree: path that does not exist in THIS environment (an artifact produced
# elsewhere, e.g. the WSL clone) is undecidable HERE, so it fails TREE UNATTESTED
# unless the caller attests the tree for this run (#655; the vocabulary is below).
# ISSUE PRECEDENCE (#659): the [issue] argument, else the DEVAGENT_ACTIVE_ISSUE pin
# (the argument wins when both are set), else the SHARED per-project issue_dir slot,
# with the tree from the shared worktree_path. run-suite.sh REFUSES at that last rung;
# this script still reads it, because making its argument mandatory is a separate
# decision (out of #659's scope). The slot is state another session moves: pass the
# issue (preship-evidence.sh <project> <Issue-N>) wherever another session is active.
# Back-compat: mr.md WITHOUT an Evidence block → single
# WARN, rc 0 (the #149 absent⇒no-gate pattern — old issues stay shippable; #654:
# not once evidence_platforms is declared and an artifact exists, see #654 PLATFORM;
# #689: nor when a step-13 artifact is stamped with another branch; #692: nor when the
# newest shellcheck artifact is not a completed scan and that family is configured;
# #697: nor when the newest suite run did not exercise file modes, see #654 b';
# note the tree resolution and guard above run first, so a dead recorded
# worktree_path or a same-project-checkout invocation still refuses even for a
# no-Evidence legacy issue — fail-closed by design, #571); an
# artifact without a tree: line (pre-#571) skips the tree check. An artifact without a
# branch: or upstream: line (pre-#660) FAILS: there is no back-compat pass for those,
# because a missing branch is the #570 shape. Block present
# → every check hard-dies. Any git/parse failure dies loud (#117/#314 — never
# "0 checked"); no prompts (safe under --auto).
# #466: the reconstruction is PER-FRAMEWORK. A bats-only project's Evidence line is
# `<ok>/<plan> bats @ <full head sha>` (NOT `…, 0 pytest`, which claimed a measured zero for an
# absent framework) and a pytest-only project's is `<passed> pytest @ <full head sha>` (previously
# the nonsense `/ bats, …`, which reconciled against itself and shipped twice). This is
# a DELIBERATE break for any single-framework mr.md drafted before #466: the mismatch
# message names the exact correct line, so remediation is one edit. An artifact
# recording `pytest: (error)` — tests present, no counts parsed — FAILS rather than
# reconciling; that state means the suite was never measured, which no Evidence line can
# honestly report. There is no OVERRIDE for it, and — unlike every other check here —
# it also runs ABOVE the no-Evidence back-compat exit, so it cannot be sidestepped by
# deleting the Evidence block (review MAJOR-2). Stated blind spot: this canNOT
# repair an artifact that already recorded `0 passed, 0 failed` for a suite that never
# ran — those reconcile as `0 pytest` and are indistinguishable here from a real zero.
# The fix is at the producer, for artifacts written at or after #466.
#
# #655/#660 PROVENANCE-RUNG VOCABULARY. Stated once, here; further #580 siblings reuse
# these names instead of minting their own.
#   Usage: preship-evidence.sh [project] [issue] [--attest-tree '<attestation>']
#                              [--attest-upstream '<attestation>']
#                              [--attest-platform '<attestation>'] [--attestable-exit]
#   rung        one provenance check on the artifact. There are three: `tree` (the #571
#               stamp), `upstream` (#660: what the producing tree's origin said about
#               its branch), and `platform` (#654: where the artifact was produced,
#               checked against the CHECKING operator's declaration). Each rung's arms
#               are listed where it runs, below.
#   verdict     the PASS line ends with ` [tree=<verdict>] [upstream=<verdict>] [platform=<verdict>]`, from:
#                 checked     decided HERE (platform: a declared entry matched);
#                 attested    decided by the CALLER, in the environment that produced
#                             the artifact, for this run; the attestation is echoed;
#                 unstamped   tree always; platform only while nothing is declared: the
#                             artifact predates the rung (no line). The upstream rung has
#                             no such pass: #660 fails a missing line;
#                 no-origin   upstream only: the producing tree has no origin, the
#                             single-tree case (nothing to compare, not a degradation).
#                 unpushed    upstream only, with tree=checked: origin has no copy of the
#                             branch the shipped tree holds (B′; the first push is at ship).
#                 undeclared  platform only: nothing is declared (no evidence_platforms); the
#                             stamp is echoed.
#   <RUNG> UNATTESTED   the failure tag (TREE UNATTESTED, UPSTREAM UNATTESTED,
#               PLATFORM UNATTESTED) for a rung this environment cannot decide and no
#               attestation covers. rc 1, like every fails+= entry.
#   --attestable-exit   (#1122, opt-in; the main-session preflight of /devagent:preship
#               passes it, the verifier never does) exit 4, not 1, when EVERY fails[]
#               entry is an ABSENT attestation: TREE UNATTESTED or UPSTREAM UNATTESTED
#               raised because no --attest-tree / --attest-upstream was supplied, which the
#               verifier can attest. Exits with it: 0 pass, 4 attestation-absent only, 1
#               any other failure or die (a refuted or malformed attestation, dirty=yes,
#               PLATFORM, the #149 exit), 9/10/11 quarantine. stderr is byte-identical to
#               the flag-less run, and without the flag nothing changes.
#   --attest-<rung> '<attestation>'   the per-run input, also spelled
#               --attest-<rung>=<attestation>.
#               tree: exactly 'head=<full sha> dirty=no path=<the artifact's tree: path>'.
#               That is what `git -C <path> rev-parse HEAD` and
#               `git -C <path> status --porcelain` printed when the caller ran them in the
#               producing environment. It must match the artifact's head: and tree:
#               exactly, so a pasted literal fails at the next commit.
#               upstream: exactly 'head=<full sha> upstream=<full sha>|(unpushed)'. That
#               is what `git -C <tree> rev-parse HEAD` and
#               `git -C <tree> ls-remote origin refs/heads/<branch>` printed there
#               ((unpushed) when ls-remote exited 0 and printed nothing). head= must match
#               the artifact's head:. An upstream=<sha> must still be contained in the
#               head being shipped, and that is decided HERE.
#               platform: exactly 'head=<full sha> platform=<the artifact's platform: line,
#               after the colon>'. NOT a fact checked in the producing environment: the
#               operator's acknowledgment that this artifact's UNDECLARED platform is
#               accepted for this run, so it is taken from the artifact by design and binds
#               to its head: and platform:. The preship verifier never passes it.
#               ARGUMENTS, never env vars, so there is no exported value to leave set (the
#               standing shape #655 rejects). DEVAGENT_TREE_GUARD_OVERRIDE answers a
#               different question (which checkout a run may act FROM) and silences no rung.
#   Stated blind spot: an attestation is a CLAIM. This script checks that it is
#   well-formed and bound to this artifact; it cannot check that the caller looked.
#   One derived from the artifact itself, not from the producing tree, passes here;
#   the verifier procedure forbids exactly that, and the PASS line records the claim.
# #660 BRANCH (not a rung: decidable here in every environment, so nothing attests it).
# The artifact's branch: must equal the issue's recorded branch (state `branch`, which
# branch.sh writes, read with the ISSUE PRECEDENCE above). A missing line, an issue with
# no recorded branch, and a mismatch each fail. A matching head: on the wrong branch is
# the #570 shape: a clone parked on a sibling's branch.
# #654 PLATFORM (the third rung). run-suite stamps `platform: os=… kernel=… fs=… modes=…`
# (grammar: scripts/lib/platform.sh). The CHECKING operator may declare, in THEIR
# config.toml, `[project.<name>] evidence_platforms = ["os=Linux fs=ext4 modes=posix", …]`; an entry
# matches when each of its key=value pairs appears in the artifact's line. The declaration
# is read once, below, and a malformed one dies before anything is decided. It governs
# BOTH exits, the main path and the #149 no-Evidence exit, so deleting the Evidence block
# cannot sidestep it (the #466 MAJOR-2 shape). Stated blind spot: the stamp is a claim the
# artifact makes; a hand-written artifact can carry any well-formed platform: line.
# #654 b' EVIDENCE LINE (intent.md ## Answers). mr.md's ## Evidence block carries the
# artifact's platform: line (templates/mr_template.md; core-draft-mr copies it whole).
# Present, it must equal the artifact's line byte for byte, and it fails when the artifact
# has no line to back it; exactly one may stand, so two or more fail as duplicated. Absent,
# it may be left out while nothing is declared (AC3), with one exception (#697): a run
# whose file_modes: line starts no-op or (unknown) makes the platform: line mandatory, and
# an mr.md with no Evidence block then fails. That is read from file_modes:, never modes=
# (lib/evidence.sh, evidence_modes_unexercised). Under evidence_platforms it always FAILS,
# attested or not, and so does an mr.md with no Evidence block (the #149 exit). The two
# exits never report the same case: see the arm, below.
# #677 ANALYZER LINES (not a rung: no PASS-line verdict. Completion is judged, by #692
# below; a version never is).
# core-draft-mr (step 14) copies every COUNTED analyzer: line of the newest step-13
# artifacts into mr.md's ## Evidence block, whole. A step-13 artifact is an analysis/*.txt
# whose basename matches _s13_re exactly (no suffix glob, so a <date>-t598-shellcheck.txt
# probe is never one), and the newest per name is that name's greatest date. Counted: each
# column-0 analyzer: line of a static artifact, of a shellcheck one only those above its
# first scope: line (#692: a finding's path can start analyzer:), and only line 2
# of an asan/ubsan/tsan one, if it starts analyzer:. One trailing CR is stripped on both
# sides, and an exact repeat counts once. An Evidence analyzer: line (column 0) that no
# counted line backs FAILS, and so does one standing twice. Each counted line the block
# omits is a WARNING (the exit status is unchanged), printed before the PASS line: so a
# whole-$output PASS pin stays green only while no shared fixture stages a stamped
# step-13 artifact. An unreadable newest artifact dies, because a gate input that cannot
# be read is not an empty set. The Evidence platform: line describes the suite run, not
# the analyzer's. Stated blind spot: the stamp is a claim the artifact makes. This arm
# runs on the main path only: the #149 no-Evidence exit picks the same artifacts, for
# #689 and #692 below, and never counts their analyzer: lines.
# #692 COMPLETED SCAN (not a rung: no PASS-line verdict). The newest shellcheck artifact
# has to be a finished scan. With a column-0 shellcheck: line, the first one is exactly
# `shellcheck: exit=0` or `shellcheck: exit=1` and a column-0 NEW findings: line follows
# it; with none (an empty scope, only Python files changed (#1066), or an artifact older
# than #675), a NEW findings: line follows the first scope: line. A later `shellcheck:
# aborted (` line unmakes either: the analyzer died after its counts. Anything else FAILS,
# on BOTH exits, whatever older artifact is clean, and its analyzer: line is not counted.
#   Declared exit: under analyze = "none" or "cmake" (absent or empty reads as cmake) the
#   artifact is a leftover of another family. It is set aside: one WARNING, and no other
#   arm reads it. That is loud to the operator only; nothing in the MR says it. A value
#   that is no known family, or a key that cannot be read, refuses.
#   Stated blind spot: any death before the artifact header writes no artifact (a missing
#   binary, no baseline, #689's tree refusals, a failed baseline diff or ls-files). The
#   newest artifact is then the previous one, and passes; the one record is step 13's row,
#   which analyze.sh puts back to [ ]. There is no record at all when analyze.sh dies
#   before it dispatches the family, or is killed by a signal: an earlier [x] stands.
#   When the disk is too full for a whole aborted line as well, cut-off counts still pass.
# #689 STEP-13 STAMPS (not a rung: no PASS-line verdict). A step-13 artifact names the tree
# it measured: head: <full sha>  dirty: yes|no, tree: <path>, branch: <branch>|(detached).
# They are read from its HEADER only, whose end is fixed per name in _s13_end, so a
# finding or tool output shaped like one is never a stamp: shellcheck, the lines before
# scope:. Static and sanitizer artifacts are not stamped yet (#921) and read as unstamped.
#   branch:  FAILS when it is not the issue's recorded branch, (detached) included; when
#            the header has other stamps but no branch: line (it reads (none)); and when
#            state records no branch. Checked on BOTH exits, so deleting the Evidence
#            block is no bypass. On the #149 exit an unreadable newest shellcheck artifact
#            fails too, after the pytest: (error) die and #654's entries.
#   head:    only WARNS when it is not HEAD, and says whether it is an ancestor (N commits
#            since), ahead, outside HEAD's history, or not an object here: steps 15 and 16
#            commit after step 13, and a rebase is the remedy for a conflict. Main path only.
#   tree:, dirty:  recorded, never judged.
# preship-preflight.sh turns a failure here into a [!] on step 17.
# Stated blind spots: the stamp is a claim the artifact makes; and an artifact with no stamp
# line (an analyzer older than #689, or a clone running old plugin scripts) passes unseen.
# #894 ONE SOURCE. The newest-artifact pick, the head:/dirty:/bats:/pytest: reads, the
# canonical suite: line, the files: count, the platform: line read and the tree rung live
# in scripts/lib/evidence.sh, and this script calls them. Its other consumer is
# scripts/evidence-stamp.sh, which WRITES the suite:, files: and platform: lines from the
# same functions, so the writer and this checker cannot rebuild a line two ways.
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
# shellcheck source=lib/paths.sh
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
# shellcheck source=lib/io.sh
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
# shellcheck source=lib/config.sh
. "$DEVAGENT_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
. "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=lib/state.sh
. "$DEVAGENT_ROOT/scripts/lib/state.sh"
# shellcheck source=lib/active.sh
. "$DEVAGENT_ROOT/scripts/lib/active.sh"
# shellcheck source=lib/platform.sh
. "$DEVAGENT_ROOT/scripts/lib/platform.sh"
# shellcheck source=lib/evidence.sh
. "$DEVAGENT_ROOT/scripts/lib/evidence.sh"

: "${DEVAGENT_GIT:=git}"

# #655/#660: take the per-run attestations out of the argument list, leaving the
# positional [project] [issue] contract unchanged. ARGUMENTS, never env vars: no exported
# value outlives the run it describes (vocabulary in the header).
attest_tree=""; attest_upstream=""; attest_platform=""; _rep_flag=""; _rep_ref=""; _pos=()
attestable_exit=false   # #1122 (header)
_attest_take() {   # <flag> <value>: the ONE table of per-rung attestation flags
  local var form ref
  case "$1" in
    --attest-tree)     var=attest_tree     form="'head=<full sha> dirty=no path=<tree>'"                  ref="#655" ;;
    --attest-platform) var=attest_platform form="'head=<full sha> platform=<the artifact's platform: line, after the colon>'" ref="#654" ;;
    --attest-upstream) var=attest_upstream form="'head=<full sha> upstream=<full sha>|(unpushed)'" ref="#660" ;;
  esac
  [ -n "$2" ] || die "preship-evidence: $1 needs a value: $form ($ref)"
  # A repeat is reported after the loop, so an unknown option later in argv still wins.
  if [ -n "${!var}" ] && [ -z "$_rep_flag" ]; then _rep_flag="$1"; _rep_ref="$ref"; fi
  printf -v "$var" '%s' "$2"
}
while [ $# -gt 0 ]; do
  case "$1" in
    --attest-tree|--attest-upstream|--attest-platform)
      _attest_take "$1" "${2-}"; shift 2 ;;
    --attest-tree=*|--attest-upstream=*|--attest-platform=*)
      _attest_take "${1%%=*}" "${1#*=}"; shift ;;
    --attestable-exit) attestable_exit=true; shift ;;
    --*) die "preship-evidence: unknown option '$1' — usage: preship-evidence.sh [project] [issue] [--attest-tree '<attestation>'] [--attest-upstream '<attestation>'] [--attest-platform '<attestation>'] (#655/#660/#654)" ;;
    *) _pos+=("$1"); shift ;;
  esac
done
[ -z "$_rep_flag" ] || die "preship-evidence: $_rep_flag given more than once — pass one attestation per run ($_rep_ref)"
set -- "${_pos[@]+"${_pos[@]}"}"

active_resolve_project_try "${1:-}" 2>/dev/null || true
project="$ACTIVE_RESOLVED_PROJECT"
[ -n "$project" ] || die "preship-evidence: project required (no arg and no active project)"
config_is_project "$project" || die "preship-evidence: unknown project '$project'"
active_guard_scope preship-evidence
quarantine_guard_marker "preship-evidence" "$project" "${2:-}"
issue_arg="${2:-}"
issue_dir="$(issue_context_dir "$project" "$issue_arg" 2>/dev/null || true)"
[ -d "$issue_dir" ] || die "preship-evidence: issue_dir not set or missing"
mr="$issue_dir/mr.md"
[ -f "$mr" ] || die "preship-evidence: no mr.md at $mr (run /devagent:draftmr first)"

# #571: resolve the tree the evidence claims are ABOUT — worktree_path else
# source_dir, the commit.sh/ship.sh rule. Strictly AFTER active_guard_scope
# above, for the same SCOPE-before-TREE reason run-suite.sh declares: a
# wrong-PROJECT invocation must still die SCOPE MISMATCH first.
active_tree_resolve "$project" "$issue_arg"     # setter-globals; never $( … )
active_guard_tree preship-evidence
work_dir="$ACTIVE_TREE_DIR"

# #654: the CHECKING operator's declaration, read ONCE (setter-globals; never $( … )).
# A malformed one dies HERE, before anything is decided (the suite_env/suite_jobs shape).
platform_declaration_resolve "$project"
_ep_where="[project.$project] evidence_platforms in $(config_path)"

# #654 PLATFORM RUNG (header "#654 PLATFORM"). Every arm; the verdict ends the PASS line
# as [platform=<verdict>]:
#   no platform: line  -> unstamped while nothing is declared (every pre-#654 artifact);
#                         FAIL once evidence_platforms is declared: a missing stamp is
#                         refused, never a bypass (the pytest: (error) precedent)
#   not the one shape  -> FAIL, declared or not: only run-suite writes this line
#   nothing declared   -> undeclared: <line>   (the facts, echoed; whether mr.md must carry
#                         the line is the Evidence arm's question, below: #697)
#   an entry matches   -> checked: <line> — matches evidence_platforms '<entry>' (decided HERE)
#   no entry matches   -> FAIL PLATFORM UNATTESTED; with a matching --attest-platform
#                         -> attested: <acknowledgment> — …
# Appends to fails[]; sets platform_verdict, _plat_attest_used, a_platform_line (the
# artifact's raw platform: line, "" when absent) and _plat_line_hint (that line, or what to
# paste when there is none). The Evidence arm and the #149 exit below read them, so the
# artifact line is parsed ONCE (register Issue-565). Called on
# BOTH exits, so the #149 exit and the main path read the same arms. The #149 exit passes
# a third argument, no-block: an acknowledgment cannot clear an mr.md with no Evidence
# block, so there the UNATTESTED message offers remedies (1) and (2) only (imPlan D10).
platform_unattested="PLATFORM UNATTESTED"
# #1122: the absent-attestation marker (lib/evidence.sh, evidence_tree_rung, resets and
# counts the tree's; the upstream rung below counts its own). Initialised HERE, before the
# #149 exit can reach _fail_exit under set -u.
EVIDENCE_ABSENT_ATTEST=0
_platform_rung() {   # <artifact file> <its head: sha> [no-block]
  local art="$1" head="$2" no_block="${3:-}" body e decl n ack_head ack_body ack_remedy
  local ack_re='^head=([[:xdigit:]]+) platform=(.+)$'
  platform_verdict=""; _plat_attest_used=false
  a_platform_line="$(evidence_platform_line "$art")"
  _plat_line_hint="${a_platform_line:-the platform: line of an artifact re-run by run-suite}"
  if [ -z "$a_platform_line" ]; then
    if $PLATFORM_DECLARED_SET; then
      fails+=("artifact has no 'platform:' line, and $_ep_where declares which platforms count, so an unstamped artifact is refused (#654). It predates #654, or came from a run-suite that does not stamp one (a clone running old plugin scripts). Re-run run-suite with this plugin's scripts, on a declared platform.")
    else
      platform_verdict="unstamped"
    fi
    return 0
  fi
  evidence_platform_check "$a_platform_line"
  body="$EVIDENCE_PLATFORM_BODY"
  if [ -n "$EVIDENCE_PLATFORM_PROBLEM" ]; then
    fails+=("$EVIDENCE_PLATFORM_PROBLEM")
    return 0
  fi
  if ! $PLATFORM_DECLARED_SET; then
    platform_verdict="undeclared: $body"
    return 0
  fi
  for e in "${PLATFORM_DECLARED[@]}"; do
    if platform_entry_matches "$e" "$body"; then
      platform_verdict="checked: $body — matches evidence_platforms '$e'"
      return 0
    fi
  done
  decl="$(_qjoin "${PLATFORM_DECLARED[@]}")"
  if [ -z "$attest_platform" ]; then
    if [ -n "$no_block" ]; then
      ack_remedy=". No acknowledgment can clear this exit: mr.md has no Evidence block (reported first), so give it one, then re-run this check."
    else
      ack_remedy="; (3) to accept THIS artifact anyway (an operator's decision, not a fix, and never one an agent makes on its own), re-run this check adding --attest-platform 'head=$head platform=$body'. The PASS line then records the acknowledgment, which binds to this artifact's head: and platform:, so every new artifact needs a new one."
    fi
    fails+=("$platform_unattested — the artifact was produced on '$body', which matches no entry of [project.$project] evidence_platforms ($decl) in $(config_path), so this check does not accept it as evidence (#654). (1) re-run run-suite on a declared platform, then re-run this check; (2) if this platform is in fact supported for $project, add an entry naming it to evidence_platforms in that file$ack_remedy")
    return 0
  fi
  _plat_attest_used=true
  if [[ "$attest_platform" =~ $ack_re ]]; then
    ack_head="${BASH_REMATCH[1]}"; ack_body="${BASH_REMATCH[2]}"; n="${#fails[@]}"
    [ "$ack_head" = "$head" ] \
      || fails+=("$platform_unattested — --attest-platform names head $ack_head but the artifact records head $head; an acknowledgment binds to one artifact (#654)")
    [ "$ack_body" = "$body" ] \
      || fails+=("$platform_unattested — --attest-platform names platform '$ack_body' but the artifact records '$body'; acknowledge the platform this artifact names (#654)")
    [ "${#fails[@]}" -gt "$n" ] \
      || platform_verdict="attested: $attest_platform — acknowledged by the caller for this run; not in this project's evidence_platforms"
  else
    fails+=("$platform_unattested — malformed --attest-platform '$attest_platform': the one accepted form is 'head=<full sha> platform=<the artifact's platform: line, after the colon>' (#654)")
  fi
}
# _qjoin <item...> - stdout: 'a', 'b', ... (the quoted list the failure messages name).
_qjoin() { local o="" x; for x; do o+="${o:+, }'$x'"; done; printf '%s' "$o"; }
# _modes_trigger <artifact> - stdout: the file_modes: token that makes the platform: line
# mandatory while nothing is declared (#697); nothing under a declaration, which requires the
# line by itself.
_modes_trigger() { $PLATFORM_DECLARED_SET || evidence_modes_unexercised "$1"; }
# _modes_clause <token> - stdout: why a run whose file modes were not exercised needs its
# platform: line, the text both exits share (#697). Reads a_platform_line, so call it only
# after _platform_rung.
_modes_clause() {
  printf '%s' "the artifact records 'file_modes: $1', so its suite run is no evidence about file modes and the MR body must say so (#697)."
  [ -n "$a_platform_line" ] \
    || printf '%s' " The artifact has no platform: line to copy: first re-run run-suite with this plugin's scripts."
}
# _fail_exit - report every fails[] entry and exit 1: the ONE FAIL report, for both exits.
# #1122: with --attestable-exit, exit 4 when every entry is an absent attestation.
_fail_exit() {
  local f
  printf 'preship-evidence: FAIL\n' >&2
  for f in "${fails[@]}"; do printf '  - %s\n' "$f" >&2; done
  if $attestable_exit && [ "${#fails[@]}" -ge 1 ] && [ "${#fails[@]}" -eq "$EVIDENCE_ABSENT_ATTEST" ]; then
    exit 4
  fi
  exit 1
}
# The #655 rule: an acknowledgment the rung did not need is warned about and ignored.
_platform_attest_warn() {
  if [ -n "$attest_platform" ] && [ "$_plat_attest_used" = false ]; then
    warn "preship-evidence: --attest-platform ignored — the platform rung did not need it (#654)"
  fi
}

issue_label="$(basename "$issue_dir")"
st_branch="$(state_ctx_get "$project" branch "$issue_arg" 2>/dev/null || true)"
case "$st_branch" in null|'""') st_branch="" ;; esac

# The newest step-13 artifacts (#677), picked above the #149 exit because #689 reads them there.
_s13_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}-(shellcheck|static|asan|ubsan|tsan)\.txt$'
# The newest per name: the greatest 8-digit date, compared as base-10 integers (locale-free;
# the shape is fixed by _s13_re, so one basename per name and date).
declare -A _s13_best=() _s13_file=()
for _s13_f in "$issue_dir"/analysis/*.txt; do
  [ -f "$_s13_f" ] || continue
  _s13_b="${_s13_f##*/}"
  [[ $_s13_b =~ $_s13_re ]] || continue
  _s13_n="${BASH_REMATCH[1]}"
  _s13_d="${_s13_b:0:4}${_s13_b:5:2}${_s13_b:8:2}"
  if [ -z "${_s13_best[$_s13_n]-}" ] || (( 10#$_s13_d > 10#${_s13_best[$_s13_n]} )); then
    _s13_best[$_s13_n]="$_s13_d"; _s13_file[$_s13_n]="$_s13_f"
  fi
done

# Where each artifact's header ends: the first line that starts with this. The one place
# that says it, read by #689's stamps and #677's counted lines. A name with no entry has
# no header rule yet (static, asan, ubsan, tsan: #921).
declare -A _s13_end=([shellcheck]='scope:')
# #689 STEP-13 STAMPS: the rules are in the header.
# _s13_stamps <file> <name> - setter-globals, never $( … ): s13_stamped, s13_head and
# s13_branch ("" when absent; the first of a kind wins). rc 1 when the file cannot be read.
# With no header-end line the file was cut off inside its header, and all of it is read.
_s13_stamps() {
  local f="$1" l end="${_s13_end[$2]-}"
  s13_stamped=false s13_head="" s13_branch=""
  [ -n "$end" ] || return 0
  [ -r "$f" ] || return 1
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l%$'\r'}"
    case "$l" in
      "$end"*) break ;;
      head:*)
        s13_stamped=true; l="${l#head:}"; l="${l#"${l%%[![:space:]]*}"}"
        [ -n "$s13_head" ] || s13_head="${l%%[[:space:]]*}" ;;
      tree:*) s13_stamped=true ;;
      branch:*)
        s13_stamped=true; l="${l#branch:}"; l="${l#"${l%%[![:space:]]*}"}"
        [ -n "$s13_branch" ] || s13_branch="$l" ;;
    esac
  done < "$f"
}
# #692 COMPLETED SCAN: the rule is in the header.
# _s13_scan_state <file> - a setter, never $( … ): s13_sc_why is "" when the shellcheck
# scan was completed, else what was found instead. rc 1 when the file cannot be read.
s13_sc_why=""
_s13_scan_state() {
  local f="$1" l status="" countable=false counted=false marker=""
  s13_sc_why=""
  [ -r "$f" ] || return 1
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l%$'\r'}"
    case "$l" in
      shellcheck:*)
        # Only the first is the status, and counts above it are not that scan's.
        if [ -z "$status" ]; then status="$l"; countable=true; counted=false
        elif [[ "$l" == 'shellcheck: aborted ('* ]]; then marker="$l"; fi ;;
      scope:*) countable=true ;;
      'NEW findings:'*) if $countable; then counted=true; fi ;;
    esac
  done < "$f"
  case "$status" in
    ''|'shellcheck: exit=0'|'shellcheck: exit=1')
      if ! $counted; then s13_sc_why="it has no count lines${marker:+ ('$marker')}"
      elif [ -n "$marker" ]; then s13_sc_why="it records '$marker' after its count lines"; fi ;;
    *) s13_sc_why="it records '$status'" ;;
  esac
}
# _s13_complete_arm - judge the newest shellcheck artifact, on both exits, before any arm
# that reads its stamps. The family is read only for an incomplete one (a python3 start).
# An unreadable artifact is left to _s13_branch_arm and #677's read, which refuse it.
# _s13_refused holds the names #677 must not count: a refused artifact backs no line, and
# none of its lines is owed.
declare -A _s13_refused=()
_s13_complete_arm() {
  local f="${_s13_file[shellcheck]-}" b fam why=""
  [ -n "$f" ] || return 0
  _s13_scan_state "$f" || return 0
  [ -n "$s13_sc_why" ] || return 0
  b="${f##*/}"
  fam="$(config_analyze_family "$project")" || fam=""
  case "$fam" in
    none|cmake)
      warn "preship-evidence: step-13 artifact $b is not a completed scan: $s13_sc_why. It is set aside, because this project's analyzer family is '$fam', not shellcheck (#692; a warning, not a failure, but an Evidence analyzer: line copied from it is not backed)"
      unset '_s13_file[shellcheck]'
      return 0 ;;
    shellcheck) ;;
    '') why=" (the analyze key cannot be read)" ;;
    *) why=" (analyze is '$fam', which is not a known family)" ;;
  esac
  _s13_refused[shellcheck]=1
  fails+=("step-13 artifact $b is not a completed scan: $s13_sc_why (#692)$why. An older artifact does not stand in for it. Re-run step 13: /devagent:analyze $project $issue_label. Or, to stop analyzing this project, set analyze = \"none\" in [project.$project] of $(config_path), which turns this refusal into a warning once the Evidence block no longer carries that artifact's analyzer: line")
}
# _s13_branch_arm [no-block] - append to fails[]. no-block (the #149 exit) also reports an
# unreadable artifact; on the main path #677's read of the same file dies.
_s13_branch_arm() {
  local n f b
  for n in shellcheck static asan ubsan tsan; do
    f="${_s13_file[$n]-}"
    [ -n "$f" ] || continue
    if ! _s13_stamps "$f" "$n"; then
      if [ -n "${1:-}" ]; then
        fails+=("cannot read step-13 artifact $f, so the branch it was taken on cannot be checked (#689). Make it readable, then re-run this check")
      fi
      continue
    fi
    $s13_stamped || continue
    b="${s13_branch:-(none)}"
    if [ -z "$st_branch" ]; then
      fails+=("no branch is recorded in state for $issue_label, so the branch '$b' of step-13 artifact ${f##*/} cannot be checked — record the issue's branch in its state (/devagent:branch writes it when it creates the branch), then re-run this check (#689, #660)")
    elif [ "$b" != "$st_branch" ]; then
      fails+=("step-13 artifact ${f##*/} was taken on branch '$b', but $issue_label's branch is '$st_branch', so it describes another branch's files (#689). With '$st_branch' checked out in '$work_dir', re-run step 13: /devagent:analyze $project $issue_label")
    fi
  done
}
# _s13_head_arm - warn when a stamped head: is not HEAD.
_s13_head_arm() {
  local n f h what counts only_h only_head
  for n in shellcheck static asan ubsan tsan; do
    f="${_s13_file[$n]-}"
    if [ -z "$f" ] || ! _s13_stamps "$f" "$n"; then continue; fi
    h="$s13_head"
    if [ -z "$h" ] || [ "$h" = "$cur_head" ]; then continue; fi
    # The commits only <h> has, then the commits only HEAD has. Only a full object id
    # reaches git, never an option, a ref name or an abbreviation.
    counts=""
    if [[ $h =~ ^([[:xdigit:]]{40}|[[:xdigit:]]{64})$ ]]; then
      counts="$("$DEVAGENT_GIT" -C "$work_dir" rev-list --left-right --count "$h...HEAD" 2>/dev/null)" || counts=""
    fi
    read -r only_h only_head <<<"$counts"
    case "$only_h:$only_head" in
      :)   what="not a commit in this checking tree, so it cannot be compared with HEAD $cur_head" ;;
      0:*) what="an ancestor of HEAD $cur_head ($only_head commit(s) since)" ;;
      *:0) what="ahead of HEAD $cur_head (this checking tree is behind the analyzed commit)" ;;
      *)   what="outside the history of HEAD $cur_head (a rebase or amend after step 13)" ;;
    esac
    warn "preship-evidence: step-13 artifact ${f##*/} measured head $h, which is $what (#689; a warning, the exit status is unchanged)"
  done
}

# Back-compat: no ## Evidence block ⇒ WARN + rc 0 (#149).
if ! grep -q '^## Evidence' "$mr"; then
  # #466 (review MAJOR-2): the #149 rule lets a LEGACY issue ship without an Evidence
  # block — it must not let ANY issue ship on evidence that was never taken. Deleting
  # two lines from mr.md used to skip the (error) refusal entirely, while four homes
  # claimed the gate could not be bypassed: an unenforced control wearing a guarantee
  # (register lawFirm Issue-14 — a "cannot be verified" state whose refusal lives only
  # in the test suite fails open at runtime). So the refusal is repeated HERE, on the
  # one path that would otherwise skip it.
  # It is a `die` on this path and a `fails+=` entry on the main path below, and the
  # asymmetry is deliberate: a suite that was never measured leaves nothing else here
  # worth reporting, whereas below the contract is to report EVERY failure in one run.
  # Same verdict, same message, two exits.
  # "No artifact at all" stays the plain #149 path — absence is not a failed
  # measurement, and the non-empty guard is what keeps it that way.
  _early_artifact="$(evidence_newest_artifact "$issue_dir")"
  # #601: the pytest body is the lib's (evidence_suite_resolve, the main path's read), so a
  # padded '(error)' is refused here exactly as it is on the main path; the exact-match
  # grep this replaced let 'pytest:   (error)' fall through to the WARN below. Declared
  # blind spot: a TRAILING blank ('(error) ') is not '(error)' on either path. It is an
  # unparseable line, and this back-compat path deliberately lets unparseable lines
  # through (#149).
  _early_pytest_body=""; _modes_tok=""
  if [ -n "$_early_artifact" ]; then
    evidence_suite_resolve "$_early_artifact"
    _early_pytest_body="$EVIDENCE_PYTEST_BODY"
    _modes_tok="$(_modes_trigger "$_early_artifact")"
  fi
  if [ "$_early_pytest_body" = "(error)" ]; then
    die "preship-evidence: artifact records 'pytest: (error)' — tests/test_*.py exist in the measured tree but pytest did not measure them (missing interpreter, a venv without pytest, an import/collection error, or a pytest that printed no summary line naming a test outcome: run-suite's warning gives the remedy, #709). The suite was NOT measured, so nothing can honestly describe it, and removing the '## Evidence' block does not make it shippable (#466). Point DEVAGENT_PYTEST_PYTHON at an interpreter that can run the suite, then re-run run-suite."
  fi
  # #654 (D5, D10): under a declaration this exit FAILS whenever an artifact exists. The
  # missing disclosure is reported FIRST: b' (intent.md ## Answers) requires an Evidence
  # platform: line once a project declares, and an mr.md with no Evidence block has none, so
  # deleting the block cannot be the bypass b' closes (the #466 MAJOR-2 shape). The rung's
  # own failures (PLATFORM UNATTESTED, a missing or malformed line) follow, and the rung is
  # told no-block, so it offers no acknowledgment: one cannot clear this exit. The main
  # path's Evidence arm never runs on this exit, so the fact is reported once.
  # #697: undeclared, a set _modes_tok fails it the same way, with its own reason. Neither,
  # or no artifact: byte-identical to #149.
  fails=()
  if [ -n "$_early_artifact" ] && { $PLATFORM_DECLARED_SET || [ -n "$_modes_tok" ]; }; then
    _platform_rung "$_early_artifact" "$(evidence_art_head "$_early_artifact")" no-block
    _platform_attest_warn
    if $PLATFORM_DECLARED_SET; then
      _nb_why="$_ep_where is declared, so the MR body must say where its evidence was produced (#654)."; _nb_hand=""
    else
      _nb_why="$(_modes_clause "$_modes_tok")"
      _nb_hand="; if this project's own MR template has no Evidence block, add one by hand"
    fi
    # Prepended, not appended: the rung ran first only because it records a_platform_line.
    fails=("mr.md has no '## Evidence' block, and $_nb_why Give mr.md its ## Evidence block (/devagent:draftmr writes it from templates/mr_template.md$_nb_hand), carrying suite:, files: and $_plat_line_hint" ${fails[@]+"${fails[@]}"})
  fi
  # #689: a step-13 analysis of another branch refuses here too, so deleting the Evidence
  # block is no way round it. After #654's entries, so that report reads as it always has.
  # #692: an unfinished shellcheck scan refuses here for the same reason.
  _s13_complete_arm
  _s13_branch_arm no-block
  [ "${#fails[@]}" -eq 0 ] || _fail_exit
  echo "preship-evidence: WARN — mr.md has no '## Evidence' block; skipping evidence checks (#149 absent⇒no-gate)" >&2
  exit 0
fi

# Extract the Evidence block (between '## Evidence' and the next '## ' / EOF).
block="$(awk '/^## Evidence/{f=1;next} /^## /{f=0} f' "$mr")"
ev_suite="$(printf '%s\n' "$block" | sed -n 's/^suite:[[:space:]]*\(.*\)$/\1/p' | head -1)"
ev_files="$(printf '%s\n' "$block" | sed -n 's/^files:[[:space:]]*\([0-9][0-9]*\)[[:space:]]*changed.*/\1/p' | head -1)"
[ -n "$ev_suite" ] || die "preship-evidence: Evidence block has no 'suite:' line"
[ -n "$ev_files" ] || die "preship-evidence: Evidence block has no 'files: <n> changed' line"
# #654 b': every platform: line of the Evidence block, WHOLE and verbatim, in order;
# ev_platform is the first ("" when there is none). The arm after the suite: comparison
# reconciles them with the artifact's. Column 0 only, so the template's indented comment
# text never matches (imPlan U12). A read loop over a here-string: no pipe for pipefail
# to break (register wf Issue-595), no subprocess, and it COUNTS, so a duplicate is seen.
# #677: the same loop collects every column-0 analyzer: line, one trailing CR stripped.
ev_platforms=(); ev_analyzers=()
while IFS= read -r _ev_line; do
  case "$_ev_line" in platform:*) ev_platforms+=("$_ev_line") ;; analyzer:*) ev_analyzers+=("${_ev_line%$'\r'}") ;; esac
done <<<"$block"
ev_platform="${ev_platforms[0]-}"

# Newest suite-count artifact (#894: lib/evidence.sh, shared with evidence-stamp.sh).
artifact="$(evidence_newest_artifact "$issue_dir")"
[ -n "$artifact" ] || die "preship-evidence: no suite-count artifact — run \`bash \"\$CLAUDE_PLUGIN_ROOT/scripts/run-suite.sh\" $project $(basename "$issue_dir")\` at HEAD (#572/#659: pass the project and the issue explicitly)"

# #894: head:/dirty:, the framework counts and bodies, and the canonical suite: line,
# read once by the shared lib (setter-globals; never $( … )). The verdict-only fields
# (notok, failed, errors) stay here: the stamper never judges green (#894 D5).
evidence_suite_resolve "$artifact"
a_head="$EVIDENCE_A_HEAD"
a_dirty="$EVIDENCE_A_DIRTY"
a_ok="$EVIDENCE_BATS_OK"
a_plan="$EVIDENCE_BATS_PLAN"
a_notok="$(sed -n 's/^bats:.*notok=\([0-9][0-9]*\).*/\1/p' "$artifact" | head -1)"
a_failed="$(sed -n 's/^pytest:.*[^0-9]\([0-9][0-9]*\) failed.*/\1/p' "$artifact" | head -1)"
# #466 (redmr): pytest ERRORS were invisible to this whole chain — an error is not a
# "failed", so `2 passed, 1 error` recorded `0 failed` and reconciled green. The bats
# side has had its equivalent invariant since #406; this is pytest's.
a_errors="$(sed -n 's/^pytest:.*[^0-9]\([0-9][0-9]*\) errors\?.*/\1/p' "$artifact" | head -1)"
# #466/#601: the framework line BODIES are the lib's (evidence_suite_resolve's comment);
# tests/preship-evidence.bats pins the padding rules.

cur_head="$("$DEVAGENT_GIT" -C "$work_dir" rev-parse HEAD 2>/dev/null || true)"
[ -n "$cur_head" ] || die "preship-evidence: could not resolve current HEAD"

fails=()

# #571/#655 TREE RUNG: every arm, and the unneeded-attestation warning, are in
# scripts/lib/evidence.sh (evidence_tree_rung, #894), shared with evidence-stamp.sh. The
# head:/dirty:/suite checks below run on EVERY arm: an attestation vouches for the
# checkout, never for the counts. tree_verdict is set HERE, before the upstream rung,
# which reads it (B′).
evidence_tree_rung preship-evidence "$artifact" "$a_head" "$work_dir" "$attest_tree"
tree_verdict="$EVIDENCE_TREE_VERDICT"
# #660 BRANCH (header).
# _art_field <key>: one artifact field, first match, whitespace after the colon stripped.
# `sed '/re/{s///p;q;}'`, not `sed … | head -1`: under this script's pipefail a sed killed
# by SIGPIPE after head exits turns the read EMPTY (register Issue-595). One match, then
# quit, so there is no pipe to break. The #660 fields read through it; the older reads
# above keep their form (a file-wide change is its own issue).
_art_field() { sed -n "/^$1:/{s/^$1:[[:space:]]*//p;q;}" "$artifact"; }
a_branch="$(_art_field branch)"
if [ -z "$a_branch" ]; then
  fails+=("artifact has no 'branch:' line — it predates #660, or came from a run-suite that does not stamp one (a clone running old plugin scripts, the #570 shape), so nothing says which branch it measured. Re-run run-suite with this plugin's scripts in the producing tree, on the issue's branch${st_branch:+ '$st_branch'} (#660)")
elif [ -z "$st_branch" ]; then
  fails+=("no branch is recorded in state for $issue_label, so the artifact's branch '$a_branch' cannot be checked — record the issue's branch in its state (/devagent:branch writes it when it creates the branch), then re-run this check (#660)")
elif [ "$a_branch" != "$st_branch" ]; then
  fails+=("artifact was produced on branch '$a_branch', but $issue_label's branch is '$st_branch' — check out '$st_branch' in the producing tree and re-run run-suite there (#660; the #570 shape: a clone parked on another issue's branch)")
fi
_s13_complete_arm   # #692: first, because it may set the shellcheck artifact aside
_s13_branch_arm   # #689: the same question, asked of the step-13 artifacts

# #660 UPSTREAM RUNG (vocabulary in the header). What the producing tree's origin said
# about its branch when run-suite asked it (a bounded ls-remote). Every arm:
#   <sha>          -> checked when the head being shipped contains it (merge-base
#                     --is-ancestor, HERE); else FAIL, since that contradicts run-suite's
#                     own BEHIND ORIGIN refusal.
#   (no-origin)    -> no-origin: the single-tree case (nothing to compare, not a degradation).
#   (unpushed)     -> origin has no such branch. With tree=checked it is the single-tree
#                     case (B′): unpushed. Otherwise a DEGRADATION, as below.
#   (unreachable)  -> origin did not answer (failed or timed out): a DEGRADATION in every tree. A
#                     DEGRADATION FAILs UPSTREAM UNATTESTED unless a matching
#                     --attest-upstream -> attested.
#   no line/other  -> FAIL: no back-compat pass (a pre-#660 artifact), and one shape per state.
# Containment has THREE answers, never two: is-ancestor 0 (contained), 1 (not contained:
# behind), anything else (128: the tip is not an object in THIS checking tree, so it is
# undecidable here; the remedy is a fetch HERE, never an accusation that the producing
# tree was behind: register Issue-458/243, improve B1).
upstream_unattested="UPSTREAM UNATTESTED"
# #660 LIMITATION (red-team): B′ passes a single-tree (unpushed) because origin, the remote
# ship pushes to, holds no copy. A project that ships to another source_remote breaks that
# premise (the fork holds a copy this check never asks), so B′ is withheld there.
_push_remote="$(config_get_project_field "$project" source_remote 2>/dev/null || true)"
_push_note=""
if [ -n "$_push_remote" ] && [ "$_push_remote" != "origin" ]; then
  _push_note=" This project ships to source_remote '$_push_remote', which this check does not ask, so a single-tree (unpushed) is not passed on its own (#660 limitation)."
fi
a_upstream="$(_art_field upstream)"
upstream_verdict=""; _up_attest_used=false
# The branch as the messages quote it: quoted when the artifact names one, else a plain
# phrase (the missing-line failure above already fired), never a quoted placeholder that
# would read as a branch name.
if [ -n "$a_branch" ]; then _up_br="'$a_branch'"; else _up_br="(branch unknown)"; fi
# _up_containment <sha> <prefix> <not-contained message>: the ONE three-answer table (above).
# Returns 0 only when the artifact's head contains <sha> here; otherwise appends the fitting
# failure, prefixed with <prefix>, and returns 1.
_up_containment() {
  local rc=0
  "$DEVAGENT_GIT" -C "$work_dir" merge-base --is-ancestor "$1" "$a_head" 2>/dev/null || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) fails+=("$2$3") ;;
    *) fails+=("${2}origin's $_up_br tip $1 is not an object in this checking tree (git merge-base --is-ancestor exited $rc), so containment cannot be decided here — fetch origin here (git -C '$work_dir' fetch origin), then re-run this check (#660)") ;;
  esac
  return 1
}
case "$a_upstream" in
  "")
    fails+=("artifact has no 'upstream:' line — it predates #660, so nothing says whether the producing tree was behind origin's $_up_br. Re-run run-suite with this plugin's scripts (#660)") ;;
  "(no-origin)")
    upstream_verdict="no-origin" ;;
  "(unreachable)"|"(unpushed)")
    if [ "$a_upstream" = "(unpushed)" ] && [ "$tree_verdict" = "checked" ] && [ -z "$_push_note" ]; then
      # #660 B′ (Q1, intent.md ## Answers): the artifact came from the very tree being
      # shipped (the tree rung decided that HERE), and origin holds no copy of its
      # branch, so no other copy can be ahead of it. The single-tree case, like
      # (no-origin): named on the PASS line, not failed. The first push is at the ship
      # step, after preship, so this is every forge-origin project's first-round state.
      upstream_verdict="unpushed"
    elif [ -z "$attest_upstream" ]; then
      EVIDENCE_ABSENT_ATTEST=$((EVIDENCE_ABSENT_ATTEST + 1))   # #1122 (header)
      fails+=("$upstream_unattested — the artifact records upstream: $a_upstream, so run-suite could not compare the producing tree with origin's $_up_br ((unreachable): its bounded call to origin failed or timed out; (unpushed): origin has no such branch), and nothing shows that tree was not behind it (#660). Either make origin reachable, or push $_up_br, and re-run run-suite in the producing tree. Or check origin THERE (git -C '<tree>' rev-parse HEAD, and git -C '<tree>' ls-remote origin refs/heads/${a_branch:-<branch>}, which must exit 0) and re-run this check adding --attest-upstream 'head=<the sha rev-parse printed> upstream=<the sha ls-remote printed, or (unpushed) if it printed nothing>'. The rung is then attested by you, and an attestation binds to this artifact's head:, so every new artifact needs a new one.$_push_note")
    else
      _up_attest_used=true
      _up_re='^head=([[:xdigit:]]+) upstream=(\(unpushed\)|[[:xdigit:]]+)$'
      if [[ "$attest_upstream" =~ $_up_re ]]; then
        _up_head="${BASH_REMATCH[1]}"; _up_tip="${BASH_REMATCH[2]}"; _n_fails="${#fails[@]}"
        [ "$_up_head" = "$a_head" ] \
          || fails+=("$upstream_unattested — --attest-upstream names head $_up_head but the artifact records head $a_head; attest the full SHA the producing tree prints now (#660)")
        if [ "$_up_tip" = "(unpushed)" ]; then
          _up_note="verified by the caller in the producing environment, not checked here"
        else
          _up_note="origin's tip as the caller saw it in the producing environment; containment checked here"
          _up_containment "$_up_tip" "$upstream_unattested — " \
            "--attest-upstream reports origin's $_up_br at $_up_tip, which the artifact's head $a_head does not contain here (git merge-base --is-ancestor exited 1): the producing tree is behind (or has diverged from) origin. Bring it up to date there and re-run run-suite, which prints the remedy (#660)" || :
        fi
        [ "${#fails[@]}" -gt "$_n_fails" ] \
          || upstream_verdict="attested: $attest_upstream — $_up_note"
      else
        fails+=("$upstream_unattested — malformed --attest-upstream '$attest_upstream': the one accepted form is 'head=<full sha> upstream=<full sha>|(unpushed)' (#660)")
      fi
    fi ;;
  *)
    if [[ "$a_upstream" =~ ^[[:xdigit:]]+$ ]]; then
      if _up_containment "$a_upstream" "" \
           "artifact records origin's $_up_br at $a_upstream, which its head $a_head does not contain here (git merge-base --is-ancestor exited 1) — run-suite refuses that shape (BEHIND ORIGIN), so this artifact did not come from it as recorded; re-run run-suite (#660)"; then
        upstream_verdict="checked"
      fi
    else
      fails+=("artifact 'upstream:' line '$a_upstream' is none of <sha> | (no-origin) | (unreachable) | (unpushed) — re-run run-suite (#660)")
    fi ;;
esac
# The #655 rule: an attestation the rung did not need is warned about and ignored.
if [ -n "$attest_upstream" ] && [ "$_up_attest_used" = false ]; then
  warn "preship-evidence: --attest-upstream ignored — the upstream rung did not need it (#660)"
fi
# #654 PLATFORM RUNG (defined above, beside the declaration it reads).
_platform_rung "$artifact" "$a_head"
_platform_attest_warn
[ "$a_head" = "$cur_head" ] || fails+=("artifact head ($a_head) != current HEAD ($cur_head) — re-run run-suite at HEAD")
[ "$a_dirty" = "no" ] || fails+=("artifact records a dirty tree (dirty=$a_dirty) — commit or clean, then re-run run-suite")
[ "${a_notok:-0}" = "0" ] || fails+=("bats notok=$a_notok (suite not green)")
# #406: a truncated bats run (killed/crashed) leaves ok<plan with notok=0 — it
# looks green but did not run every planned test. Gate on notok==0 so a
# legitimately-FAILING run (ok<plan because notok>0) is reported by the notok
# check above, not mislabeled "truncated". Empty a_ok/a_plan (the `bats: (none)`
# no-bats path) compare equal, so this does not false-fire there (#411 hardens
# the `suite: none` representation separately).
if [ "${a_notok:-0}" = "0" ] && [ "${a_ok:-}" != "${a_plan:-}" ]; then
  fails+=("bats ran ${a_ok:-?} of ${a_plan:-?} planned tests — suite truncated (fewer ran than planned, 0 failures)")
fi
[ "${a_failed:-0}" = "0" ] || fails+=("pytest failed=$a_failed (suite not green)")
[ "${a_errors:-0}" = "0" ] || fails+=("pytest errors=$a_errors (suite not green — a collection/fixture ERROR is not a 'failed' and was invisible to this check before #466)")

# The canonical suite line, rebuilt from the frameworks the artifact reports PRESENT,
# compared exactly. The per-framework forms (#411/#466) and their history are in
# scripts/lib/evidence.sh (evidence_suite_resolve), the one home this script and
# evidence-stamp.sh share (#894) — mirrored in templates/mr_template.md,
# skills/core-draft-mr/SKILL.md, agents/preship-verifier.md, scripts/lib/evidence.sh and
# scripts/evidence-stamp.sh, which move in the same commit. The (error) and unparseable
# verdicts are fails+= entries, never die: this script's contract is to accumulate and
# report EVERY failure in one run (fails=() above), and a die would hand the operator
# one failure per round-trip.
fails+=(${EVIDENCE_SUITE_PROBLEMS[@]+"${EVIDENCE_SUITE_PROBLEMS[@]}"})
expected_suite="$EVIDENCE_SUITE_LINE"
# #894: the remedy is the stamper, which writes the line from this artifact. A CRLF
# block is the exception: this check reads the CR into the line (#849), and stamping
# keeps every CR, so naming the stamper there would hand out a remedy that cannot work.
if [ "$ev_suite" != "$expected_suite" ]; then
  if [[ "$ev_suite" == *$'\r' ]]; then
    fails+=("Evidence suite line mismatch: mr.md='${ev_suite%$'\r'}' (a CRLF line) vs artifact='$expected_suite' — this check reads the CR as part of the line until #849 lands, and stamping keeps it, so convert mr.md's line endings to LF, then re-run this check (#849)")
  else
    fails+=("Evidence suite line mismatch: mr.md='$ev_suite' vs artifact='$expected_suite' — write it with \`bash \"\$CLAUDE_PLUGIN_ROOT/scripts/evidence-stamp.sh\" $project $issue_label\`, which copies the suite:, files: and platform: lines from this artifact, never by hand (#894)")
  fi
fi
# #654 b' EVIDENCE LINE (header). ev_platforms is compared with the artifact's raw line,
# which _platform_rung read above (a_platform_line: one parse, register Issue-565). Every arm:
#   two or more lines   -> FAIL, declared or not: exactly one may stand; names each, and the
#                          line to keep
#   both lines          -> byte-equal: nothing to report; else FAIL, naming the artifact's line
#   Evidence line only  -> FAIL, declared or not: no artifact line backs the disclosure
#                          (deleting it is a remedy only when nothing requires the line)
#   no Evidence line    -> FAIL under a declaration, attested or not, naming the line to
#                          paste; else FAIL when the run did not exercise file modes
#                          (#697, _modes_tok), naming the same line; else passes (AC3)
# An mr.md with NO Evidence block never gets here: the #149 exit above owns it (D10).
_modes_tok="$(_modes_trigger "$artifact")"
if [ "${#ev_platforms[@]}" -gt 1 ]; then
  fails+=("Evidence platform line duplicated: mr.md's Evidence block has ${#ev_platforms[@]} platform: lines ($(_qjoin "${ev_platforms[@]}")), and exactly one may stand (#654). Keep only this line: $_plat_line_hint")
elif [ -n "$ev_platform" ]; then
  if [ -z "$a_platform_line" ]; then
    _del_remedy="; with no evidence_platforms declared, deleting the Evidence line also clears this"
    [ -z "$_modes_tok" ] || _del_remedy=""                          # #697 would refuse next
    fails+=("Evidence platform line without an artifact line: mr.md has '$ev_platform', but the artifact has no platform: line to back it (#654). Re-run run-suite with this plugin's scripts and copy the platform: line it writes$_del_remedy")
  elif [ "$ev_platform" != "$a_platform_line" ]; then
    fails+=("Evidence platform line mismatch: mr.md='$ev_platform' vs artifact='$a_platform_line' — copy the artifact's line whole, byte for byte (#654)")
  fi
elif $PLATFORM_DECLARED_SET; then
  fails+=("Evidence platform line missing: $_ep_where is declared, so mr.md's Evidence block must say where its evidence was produced, acknowledged or not (#654). Add this line to the block: $_plat_line_hint")
elif [ -n "$_modes_tok" ]; then
  fails+=("Evidence platform line missing: $(_modes_clause "$_modes_tok") Write it with \`bash \"\$CLAUDE_PLUGIN_ROOT/scripts/evidence-stamp.sh\" $project $issue_label\`, or add this line to the block: $_plat_line_hint")
fi

# #677 ANALYZER LINES (header above): the newest step-13 artifacts' counted lines, then
# the repeated / not-backed / omitted arms. Membership and counts live in associative
# arrays keyed by the line itself; a count is a run of x's read with ${#…}, so no mr.md
# text ever reaches an arithmetic context.
# _s13_counted <file> <name> - append the file's counted analyzer: lines to s13_counted
# (a setter-global, never $( … )): every column-0 one, for a sanitizer only line 2, and for
# a name in _s13_end only those of the header.
s13_counted=(); declare -A _s13_has=()
_s13_counted() {
  local f="$1" name="$2" l i=0 end="${_s13_end[$2]-}"
  [ -r "$f" ] || die "preship-evidence: cannot read step-13 artifact $f (#677)"
  while IFS= read -r l || [ -n "$l" ]; do
    i=$((i + 1))
    l="${l%$'\r'}"
    case "$name" in asan|ubsan|tsan) [ "$i" -le 2 ] || break; [ "$i" -eq 2 ] || continue ;; esac
    if [ -n "$end" ] && [[ "$l" == "$end"* ]]; then break; fi
    case "$l" in analyzer:*) ;; *) continue ;; esac
    [ -n "${_s13_has[$l]-}" ] || { _s13_has[$l]=1; s13_counted+=("$l"); }
  done < "$f"
  return 0
}
for _s13_n in shellcheck static asan ubsan tsan; do
  [ -z "${_s13_refused[$_s13_n]-}" ] || continue
  if [ -n "${_s13_file[$_s13_n]-}" ]; then _s13_counted "${_s13_file[$_s13_n]}" "$_s13_n"; fi
done
# Each distinct Evidence line is reported once per arm, in Evidence order.
_ev_distinct=(); declare -A _ev_n=()
for _ev_a in ${ev_analyzers[@]+"${ev_analyzers[@]}"}; do
  [ -n "${_ev_n[$_ev_a]-}" ] || _ev_distinct+=("$_ev_a")
  _ev_n[$_ev_a]+=x
done
for _ev_a in ${_ev_distinct[@]+"${_ev_distinct[@]}"}; do
  if [ "${#_ev_n[$_ev_a]}" -ge 2 ]; then
    fails+=("Evidence analyzer line repeated: mr.md's Evidence block has '$_ev_a' ${#_ev_n[$_ev_a]} times, and an exact repeat is copied once (#677). Keep one")
  fi
done
if [ "${#s13_counted[@]}" -gt 0 ]; then
  _ev_unbacked="which is no counted line of a newest step-13 artifact (#677). The counted lines are: $(_qjoin "${s13_counted[@]}"). Copy them whole; never retype a version"
else
  _ev_unbacked="but no newest step-13 artifact (analysis/<date>-<shellcheck|static|asan|ubsan|tsan>.txt) carries a counted analyzer: line, so there are none to copy (#677). Delete the line"
fi
for _ev_a in ${_ev_distinct[@]+"${_ev_distinct[@]}"}; do
  [ -n "${_s13_has[$_ev_a]-}" ] || fails+=("Evidence analyzer line not backed: mr.md has '$_ev_a', $_ev_unbacked")
done
for _ev_a in ${s13_counted[@]+"${s13_counted[@]}"}; do
  [ -z "${_ev_n[$_ev_a]-}" ] || continue
  warn "preship-evidence: Evidence analyzer line omitted (#677; a warning, the exit status is unchanged) — a newest step-13 artifact carries it and mr.md's Evidence block does not. Paste it whole after platform: (or files:): $_ev_a"
done
_s13_head_arm   # #689: warnings only

# files: == diff of baseline..HEAD (baseline from state — die loud when unset).
baseline="$(state_ctx_get "$project" baseline_sha "$issue_arg" 2>/dev/null || true)"
[ -n "$baseline" ] || die "preship-evidence: baseline_sha unset — cannot verify files: (never diff against nothing)"
# #894 D6: a failed git diff is reported, never counted as 0 (register Issue-314).
if evidence_files_count "$work_dir" "$baseline"; then
  actual_files="$EVIDENCE_FILES_COUNT"
  [ "$ev_files" = "$actual_files" ] \
    || fails+=("Evidence files mismatch: mr.md=$ev_files vs git diff $baseline..HEAD=$actual_files")
else
  fails+=("Evidence files: git diff $baseline..HEAD failed — cannot count (#894)")
fi

[ "${#fails[@]}" -eq 0 ] || _fail_exit
echo "preship-evidence: PASS — mr.md Evidence matches $artifact ($expected_suite; files=$ev_files) [tree=$tree_verdict] [upstream=$upstream_verdict] [platform=$platform_verdict]" >&2
