#!/usr/bin/env bash
# scripts/dispatch-lint.sh — mechanism 4 (#360; design: Issue-333/designs/
# m4-dispatch-lint.md, normative). The dispatched-checker report gate. Four
# misfires to date (#117/#122/#76/#315) returned garbled text with zero tool uses
# and NO artifact recorded the failure. This validates, fail-loud, that "a real
# report came back" — deliberately MINIMAL (templates own full structure, #134).
#
#   dispatch-lint.sh <artifact> <expected-context> [--class review|redmr|preship|improve]
#                    [--kind full|recheck] [--prev <report>] [--adopted]
#
# PRIMARY MECHANISM (#458, register PR #524): the producer or relay WRITEs the
# artifact to a FILE, never echoes it through a prose relay — a relayed report
# comes back truncated/elided and is not verbatim. This lint is the NARROW
# BACKSTOP behind that contract: it rejects the elision SHAPES that slip it (a
# marker line, or padding with no distinct substance — #530), not a substitute
# for file-carrying.
#
# rc 0 = looks real; rc 1 + a one-line reason on stderr = reject (the carrier then
# archives + re-dispatches once, then marks [!]). Unreadable file = FAIL (fail-closed).
# rc 2 = a usage error (#929): nothing was read, and a carrier stops and shows
# stderr instead of archiving a report it never linted. An unknown class or
# --* flag, --class improve, review or redmr without --kind, --kind recheck without --prev,
# --kind, --prev or --adopted with another class, and an unreadable --prev are
# usage errors.
# --class improve (#929; spec §5.2) also checks the count line (one, inside
# ## Summary, and ### Bugs holding that many top-level items) and, for --kind
# recheck, the ## Previous bugs ledger against the --prev report's count. On
# PASS it prints bugs=<B> on stdout. A --kind full report also needs exactly one
# pothole register line, inside ## Summary (#1355):
#   Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>
#   Pothole register: read whole, <N> entries
#   Pothole register: not read whole: <reason>
# The third form passes too, and stdout is then "bugs=<B> register=partial":
# improve stops on that token before it records the run. --adopted says that the
# report was adopted earlier, maybe before this line existed, and drops the
# requirement; every other check stays. A re-check reads no register and needs
# no line, and a --prev report is never checked for one.
# --class review (#930; spec §5.2) needs --kind full|recheck too, and --prev for
# a re-check. It requires exactly one count line outside fences,
# "<B> blocking[, ...]", and prints blocking=<B> on PASS. A re-check carries one
# ## Previous findings ledger: P<i> for each blocking finding of the --prev
# report (resolved or open, once each) and N<j> for each NEW blocking finding;
# new Important and Minor findings stay in the body and are not ledgered. Known
# limit: a must-fix finding written under a "0 blocking" count goes unseen.
# --class redmr (#930) takes --kind and --prev as review does. It requires
# exactly one count line, inside ## Summary, "<B> blocking, <M> major, <m> minor,
# <I> info"; every ### heading under ## Findings is a tagged finding,
# [BLOCKING|MAJOR|MINOR|INFO|UNCLASSIFIED], or ### Chain analysis or ### Gut
# check, which count for nothing; the BLOCKING headings equal B and the MAJOR
# ones M. U counts the UNCLASSIFIED headings, which are not in the count line.
# A re-check's ## Previous findings ledger numbers the --prev report's BLOCKING,
# then MAJOR, then UNCLASSIFIED headings P1.., each resolved or open with its
# severity kept (an UNCLASSIFIED one takes any), and N<j> new blocking, major
# or unclassified; B, M and U are open plus new of each. On PASS it prints
# blocking=<B> major=<M> unclassified=<U>.
# --class preship keeps the four verdict signals (#405).
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
# shellcheck source=lib/paths.sh
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
# shellcheck source=lib/io.sh
. "$DEVAGENT_ROOT/scripts/lib/io.sh"

# _usage <text>: a usage error, exit 2 (#929). Nothing was read.
_usage() { echo "dispatch-lint: usage: $1" >&2; exit 2; }

artifact="${1:-}"
expected_context="${2:-}"
class="" kind="" prev="" have_class=0 adopted=0
shift $(( $# >= 2 ? 2 : $# )) || true
while [ $# -gt 0 ]; do
  case "$1" in
    --class|--kind|--prev)
      [ $# -ge 2 ] && [ -n "$2" ] || _usage "$1 takes a value"
      case "$1" in
        --class) class="$2"; have_class=1 ;;
        --kind) kind="$2" ;;
        --prev) prev="$2" ;;
      esac
      shift 2 ;;
    --class=*) class="${1#--class=}"; have_class=1; shift ;;
    --adopted) adopted=1; shift ;;
    --*) _usage "unknown flag $1" ;;
    *) shift ;;
  esac
done

_reject() { echo "dispatch-lint: FAIL ($artifact): $1" >&2; exit 1; }

[ -n "$artifact" ] || _usage "<artifact> required"
[ -n "$expected_context" ] || _usage "<expected-context> required (subagent|inline)"
case "$expected_context" in subagent|inline) ;; *) _usage "expected-context must be subagent|inline" ;; esac
if [ "$have_class" = 1 ]; then
  case "$class" in review|redmr|preship|improve) ;; *) _usage "--class is one of review, redmr, preship and improve" ;; esac
fi
[ "$adopted" = 0 ] || [ "$class" = improve ] || _usage "--adopted is for --class improve only"
if [ "$class" = improve ] || [ "$class" = review ] || [ "$class" = redmr ]; then
  [ -n "$kind" ] || _usage "--class $class takes --kind full|recheck"
  case "$kind" in full|recheck) ;; *) _usage "--kind is full or recheck" ;; esac
  if [ "$kind" = recheck ]; then
    [ -n "$prev" ] || _usage "--kind recheck takes --prev <report>"
    [ -f "$prev" ] && [ -r "$prev" ] || _usage "--prev is not a readable file: $prev"
  else
    [ -z "$prev" ] || _usage "--prev is for --kind recheck only"
  fi
else
  [ -z "$kind" ] && [ -z "$prev" ] || _usage "--kind and --prev are for --class improve, review and redmr only"
fi

# Fail-closed: an unreadable/absent/empty file is a reject, not a pass.
[ -f "$artifact" ] && [ -r "$artifact" ] || _reject "artifact missing or unreadable"
[ -s "$artifact" ] || _reject "artifact is empty"

line1="$(sed -n '1p' "$artifact")"
line2="$(sed -n '2p' "$artifact")"

[ "$line1" = "context: $expected_context" ] \
  || _reject "line 1 must be 'context: $expected_context' (got: '${line1:-<empty>}')"

# TOLERANT model line: tier token unconstrained (fable/inline/inherit/opus/…),
# optional free-text parenthetical. Real artifacts write 'model: opus (per-issue
# checking floor)', 'model: inherit (fallback from <tier>)', etc.
# #458: the token class admits internal hyphens so the agent-default provenance
# form ('model: agent-default (preship-verifier)' — steps 5/16/17 on a project that
# resolves no tier) parses. Hyphens are internal-only: '-leading-hyphen',
# 'opus-', 'agent-' and 'Agent-Default' all stay rejected.
printf '%s\n' "$line2" | grep -Eq '^model: [a-z]+(-[a-z]+)*( \(.*\))?$' \
  || _reject "line 2 must match 'model: <tier>[ (note)]' (got: '${line2:-<empty>}')"

# Body (lines 3..EOF): reject the ELISION shape class (#530). A relayed report —
# one echoed through another model session instead of file-carried (#458) — comes
# back truncated: an ellipsis/omission MARKER line, or a body padded to clear a
# raw line count with almost no DISTINCT substance. The file-carried artifact
# contract (see header) is the primary mechanism; this is the narrow backstop.
#
# ONE awk pass (awk exits 0 regardless of match count — no `grep -c` rc=1
# pipefail trap, #314/#316). It emits `elision=<0|1> distinct=<n>`:
#  - Shape 1 (elision marker): OUTSIDE a ``` fence (fenced lines are the
#    checker's own quoted content, exempt), a line whose trimmed+lowercased form
#    exactly equals a member of the fixed literal marker set → elision=1.
#  - Shape 2 (low distinct substance): count DISTINCT non-blank lines that are
#    not a horizontal rule and not a marker (trimmed+lowercased, deduped).
# KNOWN GAP (#530 redmr INFO): Shape 1 is fence-evadable — a marker inside a
# fence, or an unclosed fence, is exempt. This is deliberate (the file-carried
# contract is primary; Shape 2 still applies), so the lint does NOT close the
# elision class — it is the narrow backstop, not a substitute for file-carrying.
# mawk-safe (#526): literal `…` (no \x escape), no regex backreferences.
_body_stats="$(sed -n '3,$p' "$artifact" | awk '
  function trim(s){ sub(/^[[:space:]]+/,"",s); sub(/[[:space:]]+$/,"",s); return s }
  BEGIN{ elision=0
    n=split("...|…|[...]|[truncated]|[elided]|[omitted]|<elided>|<truncated>|(truncated)|(rest omitted)", M, "|")
    for(i=1;i<=n;i++) marker[tolower(M[i])]=1
  }
  { line=trim($0); low=tolower(line)
    if (line ~ /^`{3}/ || line ~ /^~{3}/) { in_fence = !in_fence; next }  # ``` or ~~~ fence
    if (line=="") next
    if (!in_fence && (low in marker)) { elision=1; next }
    if (line ~ /^-{3,}$/ || line ~ /^\*{3,}$/ || line ~ /^={3,}$/ || line ~ /^_{3,}$/) next  # horizontal rule
    if (in_fence && (low in marker)) next        # fenced quoted marker: not substance, not elision
    if (!(low in seen)) { seen[low]=1; distinct++ }
  }
  END{ printf "%d %d\n", elision, distinct }
')"
elision="${_body_stats%% *}"      # awk-emitted integers; no pipe rc exposure, no eval
distinct="${_body_stats##* }"
[ "${elision:-0}" -eq 0 ] \
  || _reject "body contains an elision/relay marker line (a relayed/truncated report — file-carry the artifact, do not echo it; #458)"
[ "${distinct:-0}" -ge 5 ] \
  || _reject "body has ${distinct:-0} distinct substantive lines (need ≥5 — a garbled/relayed report)"

# A verdict SIGNAL is required for the preship class only (#405); the review and
# redmr classes require their own count lines instead (#930, below), and a
# "## Blocking" header or a "Verdict:" line alone no longer passes them. A preship
# report may carry any of four shapes: a per-criterion PASS/FAIL (or SHIP) token,
# a house count line "N blocking, …", a "## Blocking" section header, or a
# "Verdict:" line. Accept any of these four —
# each is a human-recognizable "the checker reached a verdict" marker that a
# garbled/no-work report (the #117/#122/#76/#315 misfire class this gate exists to
# catch) does not carry. The `## Blocking` pattern deliberately does NOT match
# redmr's bracketed `### [BLOCKING]` finding header; the `Verdict:` pattern is
# line-anchored so it does not match mid-prose.
if [ "$class" = preship ] \
   && ! { grep -Eq '\b(SHIP|SHIP-WITH-NITS|FIX-BEFORE-SHIP|NO-SHIP|PASS|FAIL)\b' "$artifact" \
          || grep -Eq '[0-9]+[[:space:]]+blocking\b' "$artifact" \
          || grep -Eq '^#{1,6}[[:space:]]+Blocking\b' "$artifact" \
          || grep -Eqi '^#{0,6}[[:space:]]*verdict:' "$artifact"; }; then
  _reject "no verdict signal for --class $class (need a SHIP/PASS/FAIL token, a house count line 'N blocking, …', a '## Blocking' review section, or a 'Verdict:' line)"
fi

# --class improve (#929), --class review and --class redmr (#930): the count
# line, improve's bug list, redmr's tagged headings, and a re-check's ledger.
# Every match is bash [[ =~ ]] in the C locale on a line with its CR removed,
# never an awk interval (mawk). A line inside a ``` or ~~~ fence is quoted
# text: it is no count line, no item, no ledger line and no heading.
COUNT_RE='^([0-9]{1,4}) bugs?, [0-9]{1,4} side-effects?, [0-9]{1,4} ambigu(ity|ities)$'
LEDGER_RE='^- (P[1-9][0-9]{0,3}: (resolved|open)|N[1-9][0-9]{0,3}: new)( .*)?$'
FENCE_RE='^[[:space:]]*(```|~~~)'
ITEM_RE='^([-*]|[0-9]+\.) '
# The pothole register line (#1355). REG_CLAIM_RE is matched against the
# lowercased line: a claim is recognised loosely and accepted strictly.
REG_WHOLE_RE='^Pothole register: read whole, [1-9][0-9]{0,5} entries[[:blank:]]*$'
REG_MATCH_RE='^Pothole register: matched, (0|[1-9][0-9]{0,5}) of ([1-9][0-9]{0,5}) entries, every page returned, sha256 [0-9a-f]{12}[[:blank:]]*$'
REG_PART_RE='^Pothole register: not read whole: ([^[:space:]]|[^[:space:]].*[^[:space:]])[[:blank:]]*$'
REG_CLAIM_RE='^[[:space:]]*([-*>][[:space:]]+)?[*_`]*pothole register:'
REVIEW_COUNT_RE='^([0-9]{1,4}) blocking(, .*)?$'
REDMR_COUNT_RE='^([0-9]{1,4}) blocking, ([0-9]{1,4}) major, ([0-9]{1,4}) minor, ([0-9]{1,4}) info$'
REDMR_HEAD_RE='^### \[(BLOCKING|MAJOR|MINOR|INFO|UNCLASSIFIED)\] .'
REDMR_LEDGER_RE='^- (P[1-9][0-9]{0,3}: (resolved|open (blocking|major|minor))|N[1-9][0-9]{0,3}: new (blocking|major|unclassified))( .*)?$'

# _unfenced <file>: UNFENCED holds <file>'s lines outside fences, CR removed,
# in order; the fence lines themselves are dropped. Shared by every class that
# reads a count line or a ledger (improve, review, redmr).
_unfenced() {
  local LC_ALL=C line fence=0
  local -a body=()
  UNFENCED=()
  mapfile -t body < "$1" || return 1
  for line in "${body[@]}"; do
    line="${line%$'\r'}"
    if [[ "$line" =~ $FENCE_RE ]]; then fence=$(( ! fence )); continue; fi
    if (( fence )); then continue; fi
    UNFENCED+=("$line")
  done
}

# _improve_scan <file>: one pass over <file>'s unfenced lines. Sets
#   IMP_COUNTS  count lines inside the first ## Summary section
#   IMP_OUTSIDE count lines anywhere else
#   IMP_B       B of the last Summary count line (the one, when IMP_COUNTS is 1)
#   IMP_ITEMS   top-level items of ### Bugs: a line starting "- ", "* " or "<n>. "
#   IMP_AFTER   the heading that ends the ## Summary section
#   LEDGER      the non-blank lines of ## Previous bugs, one per element
#   IMP_REG_CLAIMS   lines of that ## Summary that claim to be the register line
#   IMP_REG_VALID    those of them in one of its three forms
#   IMP_REG_PART     those of them in the "not read whole" form
#   IMP_REG_OUTSIDE  lines in one of the three forms anywhere else
# A section ends at the next "## " or "### " heading.
_improve_scan() {
  local LC_ALL=C line sec="" summary_seen=0 form
  IMP_COUNTS=0 IMP_OUTSIDE=0 IMP_B="" IMP_ITEMS=0 IMP_AFTER=""
  IMP_REG_CLAIMS=0 IMP_REG_VALID=0 IMP_REG_PART=0 IMP_REG_OUTSIDE=0
  LEDGER=()
  _unfenced "$1" || return 1
  for line in "${UNFENCED[@]}"; do
    if [[ "$line" == '## '* || "$line" == '### '* ]]; then
      if [[ "$sec" == summary ]]; then IMP_AFTER="$line"; fi
      sec=""
      if [[ "$line" == '## Summary' ]] && (( ! summary_seen )); then sec=summary summary_seen=1
      elif [[ "$line" == '### Bugs' ]]; then sec=bugs
      elif [[ "$line" == '## Previous bugs' ]]; then sec=ledger
      fi
      continue
    fi
    if [[ "$line" =~ $COUNT_RE ]]; then
      if [[ "$sec" == summary ]]; then
        IMP_COUNTS=$(( IMP_COUNTS + 1 )) IMP_B=$(( 10#${BASH_REMATCH[1]} ))
      else
        IMP_OUTSIDE=$(( IMP_OUTSIDE + 1 ))
      fi
    fi
    form=""
    if [[ "$line" =~ $REG_WHOLE_RE ]]; then form=whole
    elif [[ "$line" =~ $REG_MATCH_RE ]] && (( BASH_REMATCH[1] <= BASH_REMATCH[2] )); then form=matched
    elif [[ "$line" =~ $REG_PART_RE && "${BASH_REMATCH[1]}" != *'<reason>'* ]]; then form=part
    fi
    if [[ "$sec" == summary ]]; then
      if [[ "${line,,}" =~ $REG_CLAIM_RE ]]; then IMP_REG_CLAIMS=$(( IMP_REG_CLAIMS + 1 )); fi
      if [[ -n "$form" ]]; then IMP_REG_VALID=$(( IMP_REG_VALID + 1 )); fi
      if [[ "$form" == part ]]; then IMP_REG_PART=$(( IMP_REG_PART + 1 )); fi
    elif [[ -n "$form" ]]; then
      IMP_REG_OUTSIDE=$(( IMP_REG_OUTSIDE + 1 ))
    fi
    case "$sec" in
      bugs) if [[ "$line" =~ $ITEM_RE ]]; then IMP_ITEMS=$(( IMP_ITEMS + 1 )); fi ;;
      ledger) if [[ "$line" == *[![:space:]]* ]]; then LEDGER+=("$line"); fi ;;
    esac
  done
}

# _review_scan <file>: one pass over <file>'s unfenced lines (#930). Sets
#   REV_COUNTS  count lines "<B> blocking[, ...]" anywhere in the report
#   REV_B       B of the last of them (the one, when REV_COUNTS is 1)
#   REV_LEDGERS the number of ## Previous findings sections
#   LEDGER      the non-blank lines of those sections, one per element
# A section ends at the next "## " or "### " heading.
_review_scan() {
  local LC_ALL=C line sec=""
  REV_COUNTS=0 REV_B="" REV_LEDGERS=0
  LEDGER=()
  _unfenced "$1" || return 1
  for line in "${UNFENCED[@]}"; do
    if [[ "$line" == '## '* || "$line" == '### '* ]]; then
      sec=""
      if [[ "$line" == '## Previous findings' ]]; then sec=ledger REV_LEDGERS=$(( REV_LEDGERS + 1 )); fi
      continue
    fi
    # The count line may follow the ledger in its section; it is no ledger line.
    if [[ "$line" =~ $REVIEW_COUNT_RE ]]; then
      REV_COUNTS=$(( REV_COUNTS + 1 )) REV_B=$(( 10#${BASH_REMATCH[1]} ))
    elif [[ "$sec" == ledger && "$line" == *[![:space:]]* ]]; then
      LEDGER+=("$line")
    fi
  done
}

# _ledger <B> <Bprev> <section> <noun>: F6 over LEDGER, shared by improve and
# review. P1..P<Bprev> each once, called resolved or open; N1..N<n> each once,
# with no gap; B = open + n. <section> and <noun> name them in a reject.
_ledger() {
  local LC_ALL=C b="$1" bprev="$2" sect="$3" noun="$4" l id num open=0 new=0 maxn=0
  local -A seen_p=() seen_n=()
  for l in "${LEDGER[@]}"; do
    [[ "$l" =~ $LEDGER_RE ]] || _reject "$sect: not a ledger line: '$l' (each line is '- P<i>: resolved' or '- P<i>: open', or '- N<j>: new', then any text)"
    id="${l#- }" id="${id%%:*}"
    num=$(( 10#${id:1} ))
    if [[ "$id" == P* ]]; then
      (( num <= bprev )) || _reject "$sect: $id is not one of the previous report's $bprev $noun"
      [[ -z "${seen_p[$num]:-}" ]] || _reject "$sect: $id is listed twice"
      seen_p[$num]=1
      if [[ "$l" == "- $id: open"* ]]; then open=$(( open + 1 )); fi
    else
      [[ -z "${seen_n[$num]:-}" ]] || _reject "$sect: $id is listed twice"
      seen_n[$num]=1 new=$(( new + 1 ))
      if (( num > maxn )); then maxn=$num; fi
    fi
  done
  (( ${#seen_p[@]} == bprev )) \
    || _reject "$sect names ${#seen_p[@]} of the previous report's $bprev $noun; each is called resolved or open once"
  (( maxn == new )) || _reject "$sect: the N ids are not N1..N$new"
  (( b == open + new )) || _reject "the count line says $b $noun, but the ledger has $open open and $new new"
}

# _redmr_scan <file>: one pass over <file>'s unfenced lines (#930). Sets
#   RED_COUNTS  count lines inside a ## Summary section; RED_OUTSIDE elsewhere
#   RED_B RED_M the B and M of the last Summary count line
#   RED_HB RED_HM RED_HU  the [BLOCKING], [MAJOR] and [UNCLASSIFIED] headings
#               under ## Findings
#   RED_BAD     the first other ### heading under ## Findings, or empty
#   RED_STRAY   the first tagged ### heading outside ## Findings, or empty
#   RED_LEDGERS the number of ## Previous findings sections; LEDGER their lines
# ### Chain analysis and ### Gut check (templates/redteam_mr.md) count for nothing.
_redmr_scan() {
  local LC_ALL=C line sec=""
  RED_COUNTS=0 RED_OUTSIDE=0 RED_B="" RED_M="" RED_HB=0 RED_HM=0 RED_HU=0 RED_BAD="" RED_STRAY="" RED_LEDGERS=0
  LEDGER=()
  _unfenced "$1" || return 1
  for line in "${UNFENCED[@]}"; do
    if [[ "$line" == '## '* ]]; then
      sec=""
      case "$line" in
        '## Summary') sec=summary ;;
        '## Findings') sec=findings ;;
        '## Previous findings') sec=ledger RED_LEDGERS=$(( RED_LEDGERS + 1 )) ;;
      esac
      continue
    fi
    if [[ "$line" == '### '* ]]; then
      if [[ "$sec" == findings ]]; then
        if [[ "$line" =~ $REDMR_HEAD_RE ]]; then
          case "${BASH_REMATCH[1]}" in
            BLOCKING) RED_HB=$(( RED_HB + 1 )) ;;
            MAJOR) RED_HM=$(( RED_HM + 1 )) ;;
            UNCLASSIFIED) RED_HU=$(( RED_HU + 1 )) ;;
          esac
        elif [[ "$line" != '### Chain analysis' && "$line" != '### Gut check' && -z "$RED_BAD" ]]; then
          RED_BAD="$line"
        fi
      else
        # A tagged finding anywhere else would be counted as nothing (#930).
        if [[ "$line" =~ $REDMR_HEAD_RE && -z "$RED_STRAY" ]]; then RED_STRAY="$line"; fi
        if [[ "$sec" == ledger ]]; then sec=""; fi
      fi
      continue
    fi
    if [[ "$line" =~ $REDMR_COUNT_RE ]]; then
      if [[ "$sec" == summary ]]; then
        RED_COUNTS=$(( RED_COUNTS + 1 )) RED_B=$(( 10#${BASH_REMATCH[1]} )) RED_M=$(( 10#${BASH_REMATCH[2]} ))
      else
        RED_OUTSIDE=$(( RED_OUTSIDE + 1 ))
      fi
      continue
    fi
    if [[ "$sec" == ledger && "$line" == *[![:space:]]* ]]; then LEDGER+=("$line"); fi
  done
}

# _redmr_ledger <B> <M> <U> <Bprev> <Mprev> <Uprev>: the re-check ledger over
# LEDGER. P1..P<Bprev> are the previous BLOCKING findings, the next <Mprev> its
# MAJOR ones, the last <Uprev> its UNCLASSIFIED ones; each is listed once,
# resolved or open, an open one with its own severity (an UNCLASSIFIED one
# with any). N1..N<n> are new, with no gap. B, M and U are open plus new.
_redmr_ledger() {
  local LC_ALL=C b="$1" m="$2" u="$3" pb="$4" pm="$5" pu="$6" l id num sev want
  local ob=0 om=0 nb=0 nm=0 nu=0 new=0 maxn=0 owed=$(( pb + pm + pu ))
  local -A seen_p=() seen_n=()
  for l in "${LEDGER[@]+"${LEDGER[@]}"}"; do
    [[ "$l" =~ $REDMR_LEDGER_RE ]] || _reject "## Previous findings: not a ledger line: '$l' (each line is '- P<i>: resolved', '- P<i>: open blocking|major|minor', or '- N<j>: new blocking|major|unclassified', then any text)"
    id="${l#- }" id="${id%%:*}"
    num=$(( 10#${id:1} ))
    if [[ "$id" == P* ]]; then
      (( num <= owed )) || _reject "## Previous findings: $id is not one of the previous report's $owed BLOCKING, MAJOR and UNCLASSIFIED findings"
      [[ -z "${seen_p[$num]:-}" ]] || _reject "## Previous findings: $id is listed twice"
      seen_p[$num]=1
      sev="${BASH_REMATCH[3]}"
      if [[ -n "$sev" ]]; then
        if (( num <= pb )); then want=blocking; elif (( num <= pb + pm )); then want=major; else want=""; fi
        [[ -z "$want" || "$sev" == "$want" ]] \
          || _reject "## Previous findings: $id was $want; an open finding keeps its severity (it says $sev)"
        case "$sev" in blocking) ob=$(( ob + 1 )) ;; major) om=$(( om + 1 )) ;; esac
      fi
    else
      [[ -z "${seen_n[$num]:-}" ]] || _reject "## Previous findings: $id is listed twice"
      seen_n[$num]=1 new=$(( new + 1 ))
      if (( num > maxn )); then maxn=$num; fi
      case "${BASH_REMATCH[4]}" in blocking) nb=$(( nb + 1 )) ;; major) nm=$(( nm + 1 )) ;; unclassified) nu=$(( nu + 1 )) ;; esac
    fi
  done
  (( ${#seen_p[@]} == owed )) \
    || _reject "## Previous findings names ${#seen_p[@]} of the previous report's $owed BLOCKING, MAJOR and UNCLASSIFIED findings; each is called resolved or open once"
  (( maxn == new )) || _reject "## Previous findings: the N ids are not N1..N$new"
  (( b == ob + nb )) || _reject "the count line says $b blocking, but the ledger has $ob open and $nb new"
  (( m == om + nm )) || _reject "the count line says $m major, but the ledger has $om open and $nm new"
  (( u == nu )) || _reject "the report has $u [UNCLASSIFIED] headings, but the ledger has $nu new unclassified"
}

case "$class" in
  improve)
    _improve_scan "$artifact" || _reject "artifact cannot be read"
    [ "$IMP_COUNTS" -eq 1 ] && [ "$IMP_OUTSIDE" -eq 0 ] \
      || _reject "--class improve needs exactly one count line 'B bugs, S side-effects, A ambiguities' inside ## Summary and none elsewhere (found $IMP_COUNTS inside, $IMP_OUTSIDE outside)"
    [ "$IMP_ITEMS" -eq "$IMP_B" ] \
      || _reject "the count line says $IMP_B bugs but ### Bugs holds $IMP_ITEMS top-level items"
    bugs="$IMP_B" register=""
    if [ "$kind" = full ]; then
      [ "$adopted" = 1 ] \
        || { [ "$IMP_REG_CLAIMS" -eq 1 ] && [ "$IMP_REG_VALID" -eq 1 ] && [ "$IMP_REG_OUTSIDE" -eq 0 ]; } \
        || _reject "--class improve --kind full needs exactly one pothole register line inside ## Summary and none elsewhere, at the start of its line and outside any code fence: 'Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>', 'Pothole register: read whole, <N> entries' or 'Pothole register: not read whole: <reason>' (found $IMP_REG_CLAIMS inside, $IMP_REG_VALID in one of the three forms, $IMP_REG_OUTSIDE outside)"
      if [ "$IMP_REG_PART" -ge 1 ]; then register=" register=partial"; fi
    fi
    if [ "$kind" = recheck ]; then
      [ "$IMP_AFTER" = '## Previous bugs' ] \
        || _reject "a re-check puts ## Previous bugs right after ## Summary (found: '${IMP_AFTER:-<none>}')"
      ledger=("${LEDGER[@]}")
      _improve_scan "$prev" || _reject "--prev cannot be read"
      [ "$IMP_COUNTS" -eq 1 ] && [ "$IMP_OUTSIDE" -eq 0 ] \
        || _reject "--prev ($prev) has no single count line inside ## Summary, so its bugs cannot be numbered"
      bprev="$IMP_B"
      LEDGER=("${ledger[@]}")
      _ledger "$bugs" "$bprev" '## Previous bugs' bugs
    fi
    echo "dispatch-lint: PASS ($artifact)" >&2
    printf 'bugs=%s%s\n' "$bugs" "$register"
    exit 0
    ;;
  review)
    _review_scan "$artifact" || _reject "artifact cannot be read"
    [ "$REV_COUNTS" -eq 1 ] \
      || _reject "--class review needs exactly one count line '<B> blocking[, ...]' outside fences (found $REV_COUNTS); count Critical and must-fix findings as blocking"
    blocking="$REV_B"
    if [ "$kind" = recheck ]; then
      [ "$REV_LEDGERS" -eq 1 ] \
        || _reject "a re-check carries exactly one ## Previous findings section (found $REV_LEDGERS)"
      ledger=("${LEDGER[@]+"${LEDGER[@]}"}")
      _review_scan "$prev" || _reject "--prev cannot be read"
      [ "$REV_COUNTS" -eq 1 ] \
        || _reject "--prev ($prev) has no single count line, so its blocking findings cannot be numbered"
      bprev="$REV_B"
      LEDGER=("${ledger[@]+"${ledger[@]}"}")
      _ledger "$blocking" "$bprev" '## Previous findings' 'blocking findings'
    fi
    echo "dispatch-lint: PASS ($artifact)" >&2
    printf 'blocking=%s\n' "$blocking"
    exit 0
    ;;
  redmr)
    _redmr_scan "$artifact" || _reject "artifact cannot be read"
    [ "$RED_COUNTS" -eq 1 ] && [ "$RED_OUTSIDE" -eq 0 ] \
      || _reject "--class redmr needs exactly one count line '<B> blocking, <M> major, <m> minor, <I> info' inside ## Summary and none elsewhere (found $RED_COUNTS inside, $RED_OUTSIDE outside)"
    [ -z "$RED_STRAY" ] \
      || _reject "a tagged finding heading belongs under ## Findings; this one is outside it: '$RED_STRAY'"
    [ -z "$RED_BAD" ] \
      || _reject "under ## Findings every ### heading is a tagged finding ([BLOCKING], [MAJOR], [MINOR], [INFO] or [UNCLASSIFIED]); this one is not: '$RED_BAD'"
    [ "$RED_HB" -eq "$RED_B" ] || _reject "the count line says $RED_B blocking but ## Findings holds $RED_HB [BLOCKING] headings"
    [ "$RED_HM" -eq "$RED_M" ] || _reject "the count line says $RED_M major but ## Findings holds $RED_HM [MAJOR] headings"
    blocking="$RED_B" major="$RED_M" unclassified="$RED_HU"
    if [ "$kind" = recheck ]; then
      [ "$RED_LEDGERS" -eq 1 ] \
        || _reject "a re-check carries exactly one ## Previous findings section (found $RED_LEDGERS)"
      ledger=("${LEDGER[@]+"${LEDGER[@]}"}")
      _redmr_scan "$prev" || _reject "--prev cannot be read"
      [ "$RED_COUNTS" -eq 1 ] && [ -z "$RED_BAD" ] \
        || _reject "--prev ($prev) has no single Summary count line or has an untagged finding heading, so its findings cannot be numbered"
      LEDGER=("${ledger[@]+"${ledger[@]}"}")
      _redmr_ledger "$blocking" "$major" "$unclassified" "$RED_HB" "$RED_HM" "$RED_HU"
    fi
    echo "dispatch-lint: PASS ($artifact)" >&2
    printf 'blocking=%s major=%s unclassified=%s\n' "$blocking" "$major" "$unclassified"
    exit 0
    ;;
esac

echo "dispatch-lint: PASS ($artifact)" >&2
