#!/usr/bin/env bats
# tests/review-rounds-docs.bats — #930: the homes of review's and redmr's
# fix-and-recheck loop pin its claims, not its phrasings: docs/fix-recheck-rounds.md
# (the loop R1 to R10, the questions, the answers), commands/review.md (the
# pointer and its deltas, the re-check dispatch, 5a's lint), agents/branch-reviewer.md
# (the re-check brief), and the report name's one spelling.
# Not tagged for Git Bash: it reads documents.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
. "${BATS_TEST_DIRNAME}/lib/changelog-text.bash"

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
_r() { awk -v n="$1" 'index($0, "**R" n " ") == 1 {on = 1; print; next} on && (/^\*\*R[0-9]+ / || /^## /) {exit} on {print}' "$LOOP" | _flat; }

# _item <file> <start> <end>: the lines from the first one starting <start>
# up to the next one starting <end>, flattened.
_item() { awk -v s="$2" -v e="$3" 'index($0, s) == 1 && !on {on = 1; print; next} on && index($0, e) == 1 {exit} on {print}' "$1" | _flat; }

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
  _in 'R8' "$r8" '0, 3 and 4 continue' 'any other exit' 'never a hold' '§5.2' '--repo <tree>'
  grep -qF 'signed-off commit' <<< "$r9"
  grep -qF 're-stamp' <<< "$r9"
  grep -qF 'Exit 3 or 4: R9, then hold with the cap question' <<< "$r10"
  grep -qF 'Tripped, exit 0: R9, then R3' <<< "$r10"
}

@test "the cap question passes question_validate for review and for redmr, with one grant tag and both leads" {
  local s S
  for s in review redmr; do
    S="${s^}"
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
  ans="$(_section "$LOOP" '## Answers' | _flat)"
  [ -n "$ans" ]
  _in '## Answers' "$ans" 'go to R3' 'note: overridden by operator answer <NN>: <open findings>' 'mark the step `[x]`' \
           'checklist-stuck.sh" --name <step> "$ISSUE_DIR" "operator aborted at <step> run <R>"' \
           'never grant yourself rounds' 'never write a `round:` or `grant:` line' 'operator-questions.md' \
           'never edit issue.md or the tracker' 'quotes the text'
  _lacks "$LOOP" '/devagent:answer' '#964'
}

@test "an answer is read by its record, not by the files on disk; an abort's answers do not reach the fresh run (#930 redmr)" {
  _in 'R2' "$(_r 2)" 'never from the files on disk' 'Step:'
  [[ "$(_r 2)" != *'otherwise the cap question'* ]]
  _in 'R7' "$(_r 7)" "after its last abort's entry"
  _in 'R8' "$(_r 8)" 'the totals of the acted-on entries R7 reads'
  _in 'Answers' "$(_flat < "$LOOP")" 'redraft.sh" <project> <issue> --retire <step>'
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
  halt="$(_section "$REV" '## Halt and ask if' | _flat)"
  grep -qF 'the holds of docs/fix-recheck-rounds.md' <<< "$halt"
}

@test "review 5a and the contract's rung 6: a lint reject is not a run, with a pointer to spec 5.2; exit 2 is a stop" {
  local a
  a="$(_item "$REV" '5a. ' '6. ')"
  [ -n "$a" ]
  _in '5a' "$a" 'not a run' '§5.2' 'exit 2' 'stop' 'inline' 'redraft.sh" <project> <issue> --adopt'
  grep -qF 'are not runs (spec §5.2)' <<< "$(_r 6)"
}

@test "review's re-check dispatch names the previous report, the fix range and mode: recheck" {
  local a
  a="$(_item "$REV" '4a. ' '5. ')"
  [ -n "$a" ]
  _in '4a' "$a" 'subagent_type: devagent:branch-reviewer' '<prev_head>..HEAD' 'mode: recheck' 'previous report' 'Report contract' 'merge commits'
  _in 'R5' "$(_r 5)" '<prev_head>..HEAD' 'mode: recheck' 'first parent' 'redraft.sh" <project> <issue> --ancestor <prev_head>'
}

@test "branch-reviewer: the re-check brief limits new findings to the fix range and its ledger example passes the lint" {
  local re
  re="$(_section "$BR" '## Re-check' | _flat)"
  [ -n "$re" ]
  _in '## Re-check' "$re" 'mode: recheck' 'only in what the fix range changed' 'first parent' 'in full' 'by answer <NN>' 'not in the ledger'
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

@test "#1331 R2 runs --resume before the answer read, and acted-on entries are the step's own" {
  local r2 names
  r2="$(_r 2)"
  _in 'R2' "$r2" 'scripts/post.sh" <project> <issue> --resume' 'skills/next/references/tracker-posts.md' 'exit 0 goes on' \
    'first write again each post it reports `closed superseded`'
  [ "$(grep -bo 'post.sh" <project>' <<<"$r2" | head -1 | cut -d: -f1)" -lt "$(grep -bo 'answer-for-step.sh"' <<<"$r2" | head -1 | cut -d: -f1)" ]
  names="$(_section "$LOOP" '## Names' | _flat)"
  _in 'Names' "$names" "An **acted-on entry** is one of the step's own questions" 'posts/<NN>-<kind>.md' 'R4, R5, R7 and R8 pass it over'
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
    "redraft.sh": (2, "redraft.sh <project> <issue> [--save | --saved | --tree | --ancestor <commit> | --retire <step> | --dispatching <step> | --held <step> | --adopt <candidate> <run> <pass|reject> | --save-replaced [--file <name>] | --blob [--file <name>] | --clear-comments]"),
    "hold.sh": (2, "hold.sh <project> <issue> --step <step-name>"),
    "checklist-stuck.sh": (2, "[--step <N> <name> | --name <step-name>] [--] <issue-dir> <reason...>"),
    "checklist-log.sh": (3, "checklist-log.sh <issue-dir> <step-name> <message...>"),
    "review-wave.sh": (3, "review-wave.sh <project> <Issue-N> <verb> [--skip]"),
    "post.sh": (2, "| post.sh <project> <issue> --resume"),
    "claims-check.sh": (2, "usage: claims-check.sh <project> <Issue-N>"),
}
takes = {"--step": 1, "--reason": 1, "--question-file": 1, "--repo": 1, "--note": 1, "--class": 1,
         "--kind": 1, "--prev": 1, "--adopt": 3, "--ancestor": 1, "--retire": 1, "--dispatching": 1, "--held": 1, "--name": 1,
         "--skip": 0, "--resume": 0}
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
  _in '2a' "$d" '<B> blocking, <M> major' '`<TRIPS>`' '`<AT-ONCE>`' 'unclassified=' 'final suite red'
}

@test "redmr 7b: a red final run is logged, then recorded as a round with its own note" {
  local b
  b="$(_item "$RED" '7b. ' '## Dispatch contract')"
  _in '7b' "$b" 'step 16 not advanced"' 'checklist-round.sh" "$ISSUE_DIR" redmr record --tripped --repo <tree> --note "final suite red (bats notok=<n>, pytest failed=<f> errors=<e>)"' \
           'The final suite run is red at <sha7>.' 'handled as exit 0' 'MAJORs only'
  _lacks "$RED" 'Whichever of this issue and #930 lands second'
  # The red line's log text precedes the record call.
  [ "$(grep -bo 'step 16 not advanced' <<< "$b" | head -1 | cut -d: -f1)" -lt "$(grep -bo 'record --tripped' <<< "$b" | head -1 | cut -d: -f1)" ]
}

@test "redteam-reviewer: the re-check brief owes BLOCKING, MAJOR and UNCLASSIFIED, limits new findings to the fix range, and its example passes the lint" {
  local re
  _has "$RTA" '### [UNCLASSIFIED] <title>' '## Chain analysis' 'B blocking, M major, m minor, I info'
  re="$(_section "$RTA" '## Re-check' | _flat)"
  [ -n "$re" ]
  _in '## Re-check' "$re" 'mode: recheck' 'BLOCKING, then MAJOR, then UNCLASSIFIED' 'keeps its severity' 'only in what the fix range changed' \
           'first parent' 'answered record' 'spec-touch question' 'mr.md'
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
  r6="$(awk '/^6\. \*\*Report validation/{on=1} on' "$CT" | _flat)"
  _in 'rung 6' "$r6" 'not a run (spec §5.2)' 'exit 2' 'stop' '(improve, redmr)'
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
  _section "$P" '## Halt and ask if' | _flat | grep -qF 'prints none'
}

# ---- Task 7: spec, requirements, README, site, changelog -------------------------

SPEC930="$R/docs/specs/2026-05-19-devagent-plugin-design.md"

@test "spec 5.2, 6.3 and 7.6 describe the review and redmr rounds with both ruling dates" {
  local s r15 r16 p l
  s="$(awk '/^### 5\.2 /{on=1} /^### 5\.3 /{on=0} on' "$SPEC930" | _flat)"
  _in '5.2' "$s" 'review-run<N>.md' 'redmr-run<N>.md' 'ignored by all three loops' 'final suite red' '--class review' '--class redmr'
  if grep -qF 'arrive with #930' <<< "$s"; then echo "5.2 still says the loops arrive with #930" >&2; return 1; fi
  r15="$(grep -E '^\| 15 \| ' "$SPEC930" | head -1)"
  r16="$(grep -E '^\| 16 \| ' "$SPEC930" | head -1)"
  for r in "$r15" "$r16"; do
    _in '6.3 row' "$r" 'docs/fix-recheck-rounds.md' '2026-11-08' '2026-12-11' '#930'
  done
  p="$(awk '/^\*\*Review and red-team rounds \(#930/{on=1} on && /^$/{exit} on' "$SPEC930" | _flat)"
  _in '7.6 paragraph' "$p" '2026-11-08' '2026-12-11' 'three rounds' '[grant: review +3]' '[grant: redmr +3]' 'override' 'no change' '[UNCLASSIFIED]'
  l="$(awk '/^### 7\.5 Dispatch contract/{on=1} /^### 7\.5 Wrong-scope/{on=0} on' "$SPEC930" | _flat)"
  _in '7.5' "$l" '--class review' '--class redmr' '[UNCLASSIFIED]' 'mode: recheck'
}

@test "requirements, README and the site describe the rounds; FR-124 is no longer in part" {
  local REQ="$R/docs/requirements.md" f n
  _fr() { awk -v id="$1" '$0 ~ "^- "id":" {on=1; print; next} on && /^- FR-|^#/{exit} on' "$REQ" | _flat; }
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

@test "the changelog has this issue's entry (#930)" {
  local e
  e="$(changelog_text "$R" | grep -E '^- \*\*Changed: .*\(#930\)\.\*\* ')"
  [ "$(grep -c '' <<< "$e")" -eq 1 ]
  for t in 'docs/fix-recheck-rounds.md' '--class review' '--class redmr' '[UNCLASSIFIED]' 'preship-preflight.sh reports' 'Spec §5.2'; do
    grep -qF -- "$t" <<< "$e" || { echo "entry lacks: $t" >&2; return 1; }
  done
}

# ---- final review fixes ------------------------------------------------------------

@test "R10: a clean run fixes what the step fixes today before its clean items" {
  local r10
  r10="$(awk '/^\*\*R10 Route\.\*\*/{on=1} /^## The questions/{exit} on' "$R/docs/fix-recheck-rounds.md" | _flat)"
  grep -qF 'Clean: fix what the step fixes today' <<< "$r10"
  grep -qF '<FIX-ITEMS>' <<< "$r10"
  [ "$(grep -bo 'fix what the step fixes today' <<< "$r10" | cut -d: -f1)" -lt "$(grep -bo '<CLEAN-ITEMS>' <<< "$r10" | cut -d: -f1)" ]
}

@test "Answers: an at-once answer's entry is logged before R7 and R8; every redmr entry ends with the open count" {
  local a
  a="$(awk '/^## Answers/{on=1} on' "$R/docs/fix-recheck-rounds.md" | _flat)"
  grep -qF 'log their entry first, then run the held check, then R7, then R8' <<< "$a"
  grep -qF 'Every redmr acted-on entry, cap and text answers included, ends' <<< "$a"
}

# ---- #1315: a report is tied to the tree its checker was dispatched at -----------

HELD='redraft.sh" <project> <issue> --held <step>'
DISP='redraft.sh" <project> <issue> --dispatching <step>'

# _before <label> <text> <a> <b>: both are in <text>, and the first <a> comes
# before the first <b>.
_before() {
  _in "$1" "$2" "$3" "$4" || return 1
  local a="${2%%"$3"*}" b="${2%%"$4"*}"
  [ "${#a}" -lt "${#b}" ] || { echo "$1: '$3' does not come before '$4'" >&2; return 1; }
}

@test "#1315 R4.1 makes the held check before the lint and R7" {
  local r41
  r41="$(_item "$LOOP" '1. The adopted report of' '2. ')"
  _before 'R4.1' "$r41" "$HELD" 'lint it'
  _before 'R4.1' "$r41" "$HELD" 'go to R7'
}

@test "#1315 Answers: an at-once answer logs its entry, makes the held check, then R7 and R8; a retire applies nothing more of it" {
  local a b
  a="$(_section "$LOOP" '## Answers' | _flat)"
  _in 'Answers' "$a" 'log their entry first, then run the held check, then R7, then R8' "$HELD" \
    'On `held=retired`' 'is not written to `mr.md` or `imPlan.md`'
  # Each of the three answers names the check before R7.
  for b in '- AC or scope `a`:' '- Approach `a`:' '- Unclassified `a`, `b` or `c`:'; do
    _before "$b" "$(_item "$LOOP" "$b" '- ')" 'the held check' 'R7'
  done
}

@test "#1315 R5 takes the subject before every dispatch; R6 again before its re-dispatch, and checks after an adoption" {
  local r5 r6 ok
  r5="$(_r 5)"; r6="$(_r 6)"
  _in 'R5' "$r5" "$DISP" 'for a full run and for a re-check, and just before the checker starts' 'no dispatch'
  # The check belongs to the adoption: the Exit 0 item, after its call.
  ok="$(_item "$LOOP" '- Exit 0: `bash' '- Exit 1')"
  _before 'R6, Exit 0' "$ok" '--adopt <candidate> <next_run> pass' "$HELD"
  _before 'R6' "$r6" "$DISP" 're-dispatch whose nudge'
}

@test "#1315 R5 and R7 stop at a retire: its answers are read by neither" {
  _in 'R7' "$(_r 7)" "after its last abort's entry or its last retire entry, whichever is later" 'ask it again'
  _in 'R5' "$(_r 5)" 'a retire entry' 'never handed over, to this re-check or a later one'
}

@test "#1315 the held check is defined once: its three answers, and none may be dropped later" {
  local n
  n="$(_section "$LOOP" '## Names' | _flat)"
  _in 'Names' "$n" 'analysis/<step>.run<n>.subject' "$HELD" '`held=same`' '`held=none`' '`held=retired`' \
    'may be dropped once no issue held across the upgrade remains' 'go to R3' 'in a wave, `mode` or `next` then names its kind'
}

@test "#1315 R8 says record does not repeat the held check" {
  _in 'R8' "$(_r 8)" '`record` does not read the subject file' 'with no error'
}

@test "#1315 review.md 5a names R6's subject call and held check" {
  _in 'review.md 5a' "$(_item "$REV" '5a. ' '6. ')" "takes the subject again before a re-dispatch" 'makes the held check after an adoption'
}

@test "spec 5.2 describes the subject file, the held check and the retire entry (#1315)" {
  _has "$R/docs/specs/2026-05-19-devagent-plugin-design.md" '`--dispatching <step>`' '`--held <step>`' '`analysis/<step>.run<n>.subject`' \
    '`held=same`' '`held=none`' '`held=retired`' \
    'run <n> retired, not recorded: the tree moved after its checker was dispatched (subject <old>, now <new>)' \
    '`record` does not repeat the check' "improve's loop has no such check"
}

@test "the changelog has this issue's entry (#1315)" {
  local cl e t
  cl="$(changelog_text "$R")"
  e="$(grep -E '^- \*\*Fixed: .*\(#1315\)\.\*\* ' <<< "$cl")"
  [ "$(grep -c '' <<< "$e")" -eq 1 ]
  for t in 'waits for an answer' 'while its checker runs' 'the same question can come again' 'empty commit' 'checklist-round.sh record'; do
    grep -qF -- "$t" <<< "$e" || { echo "entry lacks: $t" >&2; return 1; }
  done
}
