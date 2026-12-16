#!/usr/bin/env bats
# tests/review-rounds-docs.bats — #930: the homes of review's and redmr's
# fix-and-recheck loop pin its claims, not its phrasings: docs/fix-recheck-rounds.md
# (the loop R1 to R10, the questions, the answers), commands/review.md (the
# pointer and its deltas, the re-check dispatch, 5a's lint), agents/branch-reviewer.md
# (the re-check brief), and the report name's one spelling.
# Not tagged for Git Bash: it reads documents.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'

R="$PLUGIN_ROOT"
LOOP="$R/docs/fix-recheck-rounds.md"
REV="$R/commands/review.md"
BR="$R/agents/branch-reviewer.md"
CT="$R/docs/checking-dispatch-contract.md"
LINT="$R/scripts/dispatch-lint.sh"

setup() { setup_tmp_devagent_home; }
teardown() { teardown_tmp_devagent_home; }

# _flat, _has, _lacks, _section, _block and _validate.
load 'lib/rounds-docs'

# _r <N>: the loop's item R<N>, from its bold label to the next item or heading.
_r() { awk -v n="$1" 'index($0, "**R" n " ") == 1 {on = 1; print; next} on && (/^\*\*R[0-9]+ / || /^## /) {exit} on {print}' "$LOOP" | tr -s '[:space:]' ' '; }

# _item <file> <start> <end>: the lines from the first one starting <start>
# up to the next one starting <end>, flattened.
_item() { awk -v s="$2" -v e="$3" 'index($0, s) == 1 && !on {on = 1; print; next} on && index($0, e) == 1 {exit} on {print}' "$1" | tr -s '[:space:]' ' '; }

# _q <marker> <step> <Step>: the question block after <marker>, for that step.
_q() { _block "$LOOP" "$1" | sed -e "s/<step>/$2/g" -e "s/<Step>/$3/g" > "$BATS_TEST_TMPDIR/q.md"; }

@test "the loop document states R1 to R10 in order, record before the fix" {
  local i n prev=0
  [ -f "$LOOP" ]
  for i in 1 2 3 4 5 6 7 8 9 10; do
    n="$(grep -nE "^\*\*R$i " "$LOOP" | head -1 | cut -d: -f1)"
    [ -n "$n" ] || { echo "no R$i" >&2; return 1; }
    [ "$n" -gt "$prev" ] || { echo "R$i is out of order" >&2; return 1; }
    prev="$n"
  done
  grep -qF 'before any fix' <<< "$(_r 8)"
  grep -qF 'docs/fix-recheck-rounds.md' "$REV"
}

@test "record's exit table: only 0, 3 and 4 continue; 3 and 4 fix, commit and re-stamp before the hold" {
  local r8 r9 r10
  r8="$(_r 8)"; r9="$(_r 9)"; r10="$(_r 10)"
  for t in '0, 3 and 4 continue' 'any other exit' 'never a hold' '§5.2' '--repo <tree>'; do
    grep -qF -- "$t" <<< "$r8" || { echo "R8 lacks: $t" >&2; return 1; }
  done
  grep -qF 'signed-off commit' <<< "$r9"
  grep -qF 're-stamp' <<< "$r9"
  grep -qF 'Exit 3 or 4: R9, then hold with the cap question' <<< "$r10"
  grep -qF 'Tripped, exit 0: R9, then R3' <<< "$r10"
}

@test "the cap question passes question_validate for review and for redmr, with one grant tag and both leads" {
  local s S
  for s in review redmr; do
    S="$(tr '[:lower:]' '[:upper:]' <<< "${s:0:1}")${s:1}"
    _q '**The cap question.**' "$s" "$S"
    [ "$(grep -c '^- `[a-c]` ' "$BATS_TEST_TMPDIR/q.md")" -eq 3 ]
    [ "$(grep -c "\[grant: $s +3\]" "$BATS_TEST_TMPDIR/q.md")" -eq 1 ]
    run _validate "$BATS_TEST_TMPDIR/q.md" "$s"
    [ "$status" -eq 0 ] || { echo "$s: rc=$status out=$output" >&2; cat "$BATS_TEST_TMPDIR/q.md" >&2; return 1; }
  done
  _has "$LOOP" 'The fixes for the previous round made no change.' '<Step> has used its allowed rounds.' 'The final suite run is red at <sha7>.'
}

@test "the cap question takes its per-run counts from the round lines and lists fixes, open findings and every report" {
  _q '**The cap question.**' review Review
  grep -qF 'Per run, from the round lines:' "$BATS_TEST_TMPDIR/q.md"
  grep -qF 'Fixes:' "$BATS_TEST_TMPDIR/q.md"
  grep -qF 'Open findings:' "$BATS_TEST_TMPDIR/q.md"
  awk '/^## Evidence$/{on=1; next} on' "$BATS_TEST_TMPDIR/q.md" > "$BATS_TEST_TMPDIR/ev.txt"
  grep -qxF 'analysis/<date>-review-run1.md' "$BATS_TEST_TMPDIR/ev.txt"
  grep -qxF 'analysis/<date>-review-run<R>.md' "$BATS_TEST_TMPDIR/ev.txt"
  _has "$LOOP" "not from the report files" 'one path per line, run 1 to run <R>, each under its own date'
}

@test "each at-once question passes question_validate, with no grant tag" {
  local spec m s S n
  for spec in '**At once: AC or scope.**|review|Review|2' '**At once: approach.**|redmr|Redmr|2' '**At once: unclassified (redmr).**|redmr|Redmr|4'; do
    IFS='|' read -r m s S n <<< "$spec"
    _q "$m" "$s" "$S"
    [ -s "$BATS_TEST_TMPDIR/q.md" ] || { echo "no block after $m" >&2; return 1; }
    [ "$(grep -c '^- `[a-d]` ' "$BATS_TEST_TMPDIR/q.md")" -eq "$n" ] || { echo "$m: option count" >&2; return 1; }
    run grep -qF '[grant:' "$BATS_TEST_TMPDIR/q.md"
    [ "$status" -eq 1 ]
    run _validate "$BATS_TEST_TMPDIR/q.md" "$s"
    [ "$status" -eq 0 ] || { echo "$m: rc=$status out=$output" >&2; cat "$BATS_TEST_TMPDIR/q.md" >&2; return 1; }
  done
  # The unclassified question recommends BLOCKING, and says why (D10).
  _q '**At once: unclassified (redmr).**' redmr Redmr
  grep -qF -- '- `a` (recommended) BLOCKING' "$BATS_TEST_TMPDIR/q.md"
  _q '**At once: approach.**' review Review
  grep -qF -- '- `b` (recommended) Abort review' "$BATS_TEST_TMPDIR/q.md"
}

@test "the answers: grant goes to status, override writes the usual line and marks done, abort names the step and run; no self-grant" {
  local ans
  ans="$(_section "$LOOP" '## Answers' | tr -s '[:space:]' ' ')"
  [ -n "$ans" ]
  for t in 'go to R3' 'note: overridden by operator answer <NN>: <open findings>' 'mark the step `[x]`' \
           'checklist-stuck.sh" --name <step> "$ISSUE_DIR" "operator aborted at <step> run <R>"' \
           'never grant yourself rounds' 'never write a `round:` or `grant:` line' 'operator-questions.md' \
           'never edit issue.md or the tracker' 'quotes the text'; do
    grep -qF -- "$t" <<< "$ans" || { echo "## Answers lacks: $t" >&2; return 1; }
  done
  _lacks "$LOOP" '/devagent:answer' '#964'
}

@test "an acted-on form never holds a digit before blocking" {
  run grep -nE '[0-9]+[[:space:]]+blocking' "$LOOP"
  [ "$status" -eq 1 ] || { echo "a digit before blocking: $output" >&2; return 1; }
  _has "$LOOP" '; <B> blocking open' 'resolved B=<b>' 'classed B=<b> M=<m>'
}

@test "review.md points at the loop, trips on blocking only, and does not halt on it" {
  _has "$REV" 'docs/fix-recheck-rounds.md' 'Important and Minor findings never trip' 'first row not marked `[x]` or `[-]`'
  _lacks "$REV" 'The wrapped skill returns blocking findings' 'Inline runs skip the lint'
  local halt
  halt="$(_section "$REV" '## Halt and ask if' | tr -s '[:space:]' ' ')"
  grep -qF 'the holds of docs/fix-recheck-rounds.md' <<< "$halt"
}

@test "review 5a and the contract's rung 6: a lint reject is not a run, with a pointer to spec 5.2; exit 2 is a stop" {
  local a
  a="$(_item "$REV" '5a. ' '6. ')"
  [ -n "$a" ]
  for t in 'not a run' '§5.2' 'exit 2' 'stop' 'inline' 'redraft.sh" <project> <issue> --adopt'; do
    grep -qF -- "$t" <<< "$a" || { echo "5a lacks: $t" >&2; return 1; }
  done
  grep -qF 'are not runs (spec §5.2)' <<< "$(_r 6)"
}

@test "review's re-check dispatch names the previous report, the fix range and mode: recheck" {
  local a
  a="$(_item "$REV" '4a. ' '5. ')"
  [ -n "$a" ]
  for t in 'subagent_type: devagent:branch-reviewer' '<prev_head>..HEAD' 'mode: recheck' 'previous report' 'Report contract' 'merge commits'; do
    grep -qF -- "$t" <<< "$a" || { echo "4a lacks: $t" >&2; return 1; }
  done
  for t in '<prev_head>..HEAD' 'mode: recheck' 'first parent' 'redraft.sh" <project> <issue> --ancestor <prev_head>'; do
    grep -qF -- "$t" <<< "$(_r 5)" || { echo "R5 lacks: $t" >&2; return 1; }
  done
}

@test "branch-reviewer: the re-check brief limits new findings to the fix range and its ledger example passes the lint" {
  local re
  re="$(_section "$BR" '## Re-check' | tr -s '[:space:]' ' ')"
  [ -n "$re" ]
  for t in 'mode: recheck' 'only in what the fix range changed' 'first parent' 'in full' 'by answer <NN>' 'not in the ledger'; do
    grep -qF -- "$t" <<< "$re" || { echo "## Re-check lacks: $t" >&2; return 1; }
  done
  # The example, under a two-blocking previous report, passes the real lint.
  { printf 'context: subagent\nmodel: fable\n\n# Review\n\n## Summary\n2 blocking, 1 important\n\n### Critical\n- one\n- two\n'; } > "$BATS_TEST_TMPDIR/prev.md"
  { printf 'context: subagent\nmodel: fable\n\n# Re-check of run 1\n\n'; _block "$BR" 'Example'; } > "$BATS_TEST_TMPDIR/r.md"
  run --separate-stderr "$LINT" "$BATS_TEST_TMPDIR/r.md" subagent --class review --kind recheck --prev "$BATS_TEST_TMPDIR/prev.md"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; cat "$BATS_TEST_TMPDIR/r.md" >&2; return 1; }
  [ "$output" = blocking=2 ]
}

@test "the report name has one spelling in its homes" {
  _has "$LOOP" 'analysis/<date>-<step>-run<n>.md' 'analysis/<date>-<step>-run<next_run>.candidate.md'
  _has "$REV" 'analysis/<date>-review-run<next_run>.candidate.md' 'see analysis/<date>-review-run<R>.md'
  run grep -nE 'review-r<|review-r[0-9]|YYYY-MM-DD-review\.md' "$REV"
  [ "$status" -eq 1 ] || { echo "review.md keeps an old name: $output" >&2; return 1; }
}

# Executed docs (register: seed 461/561/583, workflow 597/1229): every scripts
# call in the loop document names flags its script has, and as many positional
# arguments as the script's usage line takes. The table's usage fragments are
# read from each script, so a script's usage change reddens here. After
# tests/skill_core_preship.bats's required-checks usage pin.
@test "every scripts call in fix-recheck-rounds.md matches its script's usage (flags and arity)" {
  run python3 - "$LOOP" "$R/scripts" <<'PY'
import re, shlex, sys, pathlib
doc, sd = sys.argv[1], pathlib.Path(sys.argv[2])
usage = {  # script: (positional count, a fragment of its usage text)
    "answer-for-step.sh": (3, "<project> <issue> <step> [--blocking | --notify-only]"),
    "checklist-round.sh": (3, "checklist-round.sh <issue-dir> <scope> status"),
    "dispatch-lint.sh": (2, "dispatch-lint.sh <artifact> <expected-context>"),
    "redraft.sh": (2, "redraft.sh <project> <issue> [--save | --saved | --tree | --ancestor <commit> | --adopt <candidate> <run> <pass|reject>]"),
    "hold.sh": (2, "hold.sh <project> <issue> --step <step-name>"),
    "checklist-stuck.sh": (2, "[--step <N> <name> | --name <step-name>] [--] <issue-dir> <reason...>"),
    "checklist-log.sh": (3, "checklist-log.sh <issue-dir> <step-name> <message...>"),
}
takes = {"--step": 1, "--reason": 1, "--question-file": 1, "--repo": 1, "--note": 1, "--class": 1,
         "--kind": 1, "--prev": 1, "--adopt": 3, "--ancestor": 1, "--name": 1}
text = open(doc, encoding="utf-8").read()
calls = re.findall(r'bash "\$\{CLAUDE_PLUGIN_ROOT\}/scripts/([a-z-]+\.sh)"([^`\n]*)', text)
bad = []
if len(calls) < 8:
    bad.append(f"only {len(calls)} calls found")
for script, rest in calls:
    if script not in usage:
        bad.append(f"{script}: not in the table"); continue
    src = (sd / script).read_text(encoding="utf-8")
    want, frag = usage[script]
    if frag not in src:
        bad.append(f"{script}: its usage no longer reads '{frag}'")
    words = shlex.split(rest.replace("<subagent|inline>", "CTX").replace("<pass|reject>", "pass"))
    pos, i = 0, 0
    while i < len(words):
        w = words[i]
        if w.startswith("--"):
            if w not in src:
                bad.append(f"{script}: no flag {w}")
            i += 1 + takes.get(w, 0)
        else:
            pos += 1; i += 1
    if pos != want:
        bad.append(f"{script}: {pos} positional arguments, its usage takes {want}: {rest.strip()}")
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF 'tests/review-rounds-docs.bats' "$LOOP"
}

# ---- Task 4: redmr --------------------------------------------------------------

RED="$R/commands/redmr.md"
RTA="$R/agents/redteam-reviewer.md"
CRS="$R/skills/core-redmr/SKILL.md"

@test "redmr.md: BLOCKING trips, MAJOR does not, and the log line is byte-identical" {
  _has "$RED" 'docs/fix-recheck-rounds.md' 'first row not marked `[x]` or `[-]`' 'MAJOR does not trip' \
    'bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" redmr "Red-team: B blocking, M major, m minor, I info (template: $TEMPLATE_PATH); note: $NOTE"'
  _lacks "$RED" 'If B > 0, do not advance: report the failure' 'BLOCKING findings — do NOT advance to ship.'
  local six
  six="$(_item "$RED" '6. ' '7. ')"
  grep -qF 'tripped round' <<< "$six"
  grep -qF 'not a question' <<< "$six"
}

@test "redmr.md's deltas name the note with both counts" {
  local d
  d="$(_item "$RED" '2a. ' '3. ')"
  for t in '<B> blocking, <M> major' '`<TRIPS>`' '`<AT-ONCE>`' 'unclassified=' 'final suite red'; do
    grep -qF -- "$t" <<< "$d" || { echo "2a lacks: $t" >&2; return 1; }
  done
}

@test "redmr 7b: a red final run is logged, then recorded as a round with its own note" {
  local b
  b="$(_item "$RED" '7b. ' '## Dispatch contract')"
  for t in 'step 16 not advanced"' 'checklist-round.sh" "$ISSUE_DIR" redmr record --tripped --repo <tree> --note "final suite red (bats notok=<n>, pytest failed=<f> errors=<e>)"' \
           'The final suite run is red at <sha7>.' 'handled as exit 0' 'MAJORs only'; do
    grep -qF -- "$t" <<< "$b" || { echo "7b lacks: $t" >&2; return 1; }
  done
  _lacks "$RED" 'Whichever of this issue and #930 lands second'
  # The red line's log text precedes the record call.
  [ "$(grep -bo 'step 16 not advanced' <<< "$b" | head -1 | cut -d: -f1)" -lt "$(grep -bo 'record --tripped' <<< "$b" | head -1 | cut -d: -f1)" ]
}

@test "redteam-reviewer: the re-check brief owes BLOCKING, MAJOR and UNCLASSIFIED, limits new findings to the fix range, and its example passes the lint" {
  local re
  _has "$RTA" '### [UNCLASSIFIED] <title>' '## Chain analysis' 'B blocking, M major, m minor, I info'
  re="$(_section "$RTA" '## Re-check' | tr -s '[:space:]' ' ')"
  [ -n "$re" ]
  for t in 'mode: recheck' 'BLOCKING, then MAJOR, then UNCLASSIFIED' 'keeps its severity' 'only in what the fix range changed' \
           'first parent' 'answered record' 'spec-touch question' 'mr.md'; do
    grep -qF -- "$t" <<< "$re" || { echo "## Re-check lacks: $t" >&2; return 1; }
  done
  printf 'context: subagent\nmodel: fable\n\n# Red-team review\n\n## Summary\n1 blocking, 1 major, 0 minor, 0 info\n\n## Findings\n### [BLOCKING] p1\nx\n### [MAJOR] p2\ny\n' > "$BATS_TEST_TMPDIR/prev.md"
  { printf 'context: subagent\nmodel: fable\n\n'; _block "$RTA" 'Example'; } > "$BATS_TEST_TMPDIR/r.md"
  run --separate-stderr "$LINT" "$BATS_TEST_TMPDIR/r.md" subagent --class redmr --kind recheck --prev "$BATS_TEST_TMPDIR/prev.md"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; cat "$BATS_TEST_TMPDIR/r.md" >&2; return 1; }
  [[ "$output" == blocking=* ]]
}

@test "core-redmr: a re-check branch, still a pure fork prompt" {
  _has "$CRS" 'mode: recheck' '## Re-check' 'analysis/<date>-redmr-run<next_run>.candidate.md'
  grep -q '^context: fork$' "$CRS"
  grep -q '^agent: devagent:redteam-reviewer$' "$CRS"
  _lacks "$CRS" 'YYYY-MM-DD-redmr.md'
}

@test "the dispatch contract: redmr's runs and re-checks, its CLASS row, rung 6's non-run and exit 2, inline redmr linted" {
  local row r6
  _has "$CT" 'docs/fix-recheck-rounds.md' 'fix range `<prev_head>..HEAD`'
  row="$(grep -F '| `<CLASS>` |' "$CT")"
  grep -qF -- '--class redmr --kind <kind>' <<< "$row"
  r6="$(awk '/^6\. \*\*Report validation/{on=1} on' "$CT" | tr -s '[:space:]' ' ')"
  for t in 'not a run (spec §5.2)' 'exit 2' 'stop' '(improve, redmr)'; do
    grep -qF -- "$t" <<< "$r6" || { echo "rung 6 lacks: $t" >&2; return 1; }
  done
  [ "$(grep -c '^ *```bash' "$CT")" -eq 1 ]
  _has "$RED" '--class redmr --kind <kind>'
}

@test "the redmr report name has one spelling in its homes" {
  _has "$RED" 'analysis/<date>-redmr-run<next_run>.candidate.md'
  run grep -nE 'YYYY-MM-DD-redmr\.md|redmr-r<' "$RED" "$CRS"
  [ "$status" -eq 1 ] || { echo "an old name: $output" >&2; return 1; }
}

# ---- Task 6: the report readers -------------------------------------------------

@test "preship, core-preship, the verifier and lessons-learned read per-run and legacy names" {
  local P="$R/commands/preship.md" CP="$R/skills/core-preship/SKILL.md" V="$R/agents/preship-verifier.md" LL="$R/skills/core-lessons-learned/SKILL.md"
  _has "$P" 'preship-preflight.sh" reports <project> <Issue-N> "$ISSUE_DIR"' 'review: <path> [<path> ...]|none' 'chain since its last full run'
  # <INPUTS> keeps its sentence byte for byte (skill_core_preship.bats pins it) and adds one naming the call.
  _has "$P" 'and the latest-dated review/redmr artifacts, plus the diff spec' 'step 2'"'"'s `reports` call'
  _has "$CP" 'preship-preflight.sh" reports <project> <Issue-N> <issue-dir>' 'chain'
  _has "$V" 'the highest run of the latest date' 'chain since its last full run'
  [ "$(_flat "$V" | grep -o 'the highest run of the latest date' | wc -l)" -ge 2 ]
  _has "$LL" '*-redmr-run<N>.md' '*-redmr.md' '*-redmr-r<N>.md'
  run grep -n 'latest-dated' "$CP" "$V"
  [ "$status" -eq 1 ] || { echo "still latest-dated: $output" >&2; return 1; }
  # The halt bullet names the call's none.
  _section "$P" '## Halt and ask if' | tr -s '[:space:]' ' ' | grep -qF 'prints none'
}

# ---- Task 7: spec, requirements, README, site, changelog -------------------------

SPEC930="$R/docs/specs/2026-05-19-devagent-plugin-design.md"

@test "spec 5.2, 6.3 and 7.6 describe the review and redmr rounds with both ruling dates" {
  local s r15 r16 p l
  s="$(awk '/^### 5\.2 /{on=1} /^### 5\.3 /{on=0} on' "$SPEC930" | tr -s '[:space:]' ' ')"
  for t in 'review-run<N>.md' 'redmr-run<N>.md' 'ignored by all three loops' 'final suite red' '--class review' '--class redmr'; do
    grep -qF -- "$t" <<< "$s" || { echo "5.2 lacks: $t" >&2; return 1; }
  done
  if grep -qF 'arrive with #930' <<< "$s"; then echo "5.2 still says the loops arrive with #930" >&2; return 1; fi
  r15="$(grep -E '^\| 15 \| ' "$SPEC930" | head -1)"
  r16="$(grep -E '^\| 16 \| ' "$SPEC930" | head -1)"
  for r in "$r15" "$r16"; do
    for t in 'docs/fix-recheck-rounds.md' '2026-11-08' '2026-12-11' '#930'; do
      grep -qF -- "$t" <<< "$r" || { echo "6.3 row lacks: $t" >&2; return 1; }
    done
  done
  p="$(awk '/^\*\*Review and red-team rounds \(#930/{on=1} on && /^$/{exit} on' "$SPEC930" | tr -s '[:space:]' ' ')"
  for t in '2026-11-08' '2026-12-11' 'three rounds' '[grant: review +3]' '[grant: redmr +3]' 'override' 'no change' '[UNCLASSIFIED]'; do
    grep -qF -- "$t" <<< "$p" || { echo "7.6 paragraph lacks: $t" >&2; return 1; }
  done
  l="$(awk '/^### 7\.5 Dispatch contract/{on=1} /^### 7\.5 Wrong-scope/{on=0} on' "$SPEC930" | tr -s '[:space:]' ' ')"
  for t in '--class review' '--class redmr' '[UNCLASSIFIED]' 'mode: recheck'; do
    grep -qF -- "$t" <<< "$l" || { echo "7.5 lacks: $t" >&2; return 1; }
  done
}

@test "requirements, README and the site describe the rounds; FR-124 is no longer in part" {
  local REQ="$R/docs/requirements.md" f n
  _fr() { awk -v id="$1" '$0 ~ "^- "id":" {on=1; print; next} on && /^- FR-|^#/{exit} on' "$REQ" | tr -s '[:space:]' ' '; }
  f="$(_fr FR-124)"
  if grep -qF 'Shipped in part' <<< "$f"; then echo "FR-124 still says Shipped in part" >&2; return 1; fi
  grep -qF '#929' <<< "$f"
  grep -qF '#930' <<< "$f"
  grep -qF '#930' <<< "$(_fr FR-123)"
  for n in FR-34 FR-35; do grep -qF 'rounds' <<< "$(_fr "$n")" || { echo "$n lacks rounds" >&2; return 1; }; done
  f="$(_fr FR-37)"
  grep -qF 'review report' <<< "$f"
  grep -qF 'redmr report' <<< "$f"
  _has "$R/README.md" '[grant: review +3]' '[grant: redmr +3]' 'docs/fix-recheck-rounds.md'
  for n in 15 16; do
    grep -E "^\| $n +\| " "$R/docs-site/workflow.md" | grep -qF 're-check' || { echo "site row $n lacks re-check" >&2; return 1; }
  done
}

@test "changelog.d/930.md is the fragment for this issue" {
  local c="$R/changelog.d/930.md"
  [ -f "$c" ]
  [ "$(grep -c '' "$c")" -eq 1 ]
  grep -qE '^- \*\*Changed: .*\(#930\)\.\*\* ' "$c"
  for t in 'docs/fix-recheck-rounds.md' '--class review' '--class redmr' '[UNCLASSIFIED]' 'preship-preflight.sh reports' 'Spec §5.2'; do
    grep -qF -- "$t" "$c" || { echo "fragment lacks: $t" >&2; return 1; }
  done
}

# ---- final review fixes ------------------------------------------------------------

@test "R10: a clean run fixes what the step fixes today before its clean items" {
  local r10
  r10="$(awk '/^\*\*R10 Route\.\*\*/{on=1} /^## The questions/{exit} on' "$R/docs/fix-recheck-rounds.md" | tr -s '[:space:]' ' ')"
  grep -qF 'Clean: fix what the step fixes today' <<< "$r10"
  grep -qF '<FIX-ITEMS>' <<< "$r10"
  [ "$(grep -bo 'fix what the step fixes today' <<< "$r10" | cut -d: -f1)" -lt "$(grep -bo '<CLEAN-ITEMS>' <<< "$r10" | cut -d: -f1)" ]
}

@test "Answers: an at-once answer's entry is logged before R7 and R8; every redmr entry ends with the open count" {
  local a
  a="$(awk '/^## Answers/{on=1} on' "$R/docs/fix-recheck-rounds.md" | tr -s '[:space:]' ' ')"
  grep -qF 'log their entry first, then R7, then R8' <<< "$a"
  grep -qF 'Every redmr acted-on entry, cap and text answers included, ends' <<< "$a"
}
