#!/usr/bin/env bats

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

setup() {
  HARNESS="$BATS_TEST_DIRNAME/lib/skill-fixture-check.sh"
  SKILL="$BATS_TEST_DIRNAME/../skills/core-impact"
  FIXT="$BATS_TEST_DIRNAME/fixtures/issue-impact"
}

@test "core-impact passes structural checks" {
  run bash "$HARNESS" "$SKILL" "$FIXT"
  [ "$status" -eq 0 ]
}

@test "core-impact distinguishes quantifiable vs qualitative" {
  grep -qi 'quantif' "$SKILL/SKILL.md"
  grep -qi 'qualitat' "$SKILL/SKILL.md"
}

@test "core-impact writes to issue dir" {
  grep -q 'impact.md' "$SKILL/SKILL.md"
}

@test "core-impact fixture exists" {
  [ -s "$FIXT/issue.md" ]
  [ -s "$FIXT/actualWork.md" ]
  [ -s "$FIXT/checklist.md" ]
}

@test "core-impact step 6 runs cost-report with --project and --issue and records both line labels (#730)" {
  cmd="$(awk '/^6\. \*\*Workflow cost\.\*\*/ { f = 1 } f && /cost-report\.sh/ { print; exit }' "$SKILL/SKILL.md")"
  [ -n "$cmd" ]
  printf '%s\n' "$cmd" | grep -qF -- '--project <project>'
  printf '%s\n' "$cmd" | grep -qF -- '--issue <Issue-N>'
  grep -qF -- '- Workflow cost: <line>' "$SKILL/SKILL.md"
  grep -qF -- "- Workflow cost (unattributed to a project, may include other projects' work): <line>" "$SKILL/SKILL.md"
  grep -qF -- '(N transcript file(s) skipped; undercount)' "$SKILL/SKILL.md"
}

@test "core-impact step 6 passes --time and records the Workflow time line (#733)" {
  cmd="$(awk '/^6\. \*\*Workflow cost\.\*\*/ { f = 1 } f && /cost-report\.sh/ { print; exit }' "$SKILL/SKILL.md")"
  [ -n "$cmd" ]
  printf '%s\n' "$cmd" | grep -qF -- '--time'
  printf '%s\n' "$cmd" | grep -qF -- '--project <project>'
  printf '%s\n' "$cmd" | grep -qF -- '--issue <Issue-N>'
  grep -qF -- '- Workflow time: <time line> (<rule line>)' "$SKILL/SKILL.md"
  grep -qF -- '<project>/<Issue-N> time:' "$SKILL/SKILL.md"
  grep -qF -- 'time rule:' "$SKILL/SKILL.md"
  grep -qF -- "- Workflow time (unattributed to a project, may include other projects' work): <time line> (<rule line>)" "$SKILL/SKILL.md"
  grep -qF -- '- Workflow time: not measured' "$SKILL/SKILL.md"
}

@test "core-impact step 6 says per-issue cost excludes overhead and names --overhead (#732)" {
  x="$(awk '/^6\. \*\*Workflow cost\.\*\*/ { f = 1; print; next } f && (/^[0-9]+\. \*\*/ || /^## /) { exit } f { print }' "$SKILL/SKILL.md" | tr '\n' ' ' | tr -s ' ')"
  [ "${#x}" -ge 200 ]
  printf '%s\n' "$x" | grep -qF -- 'excludes overhead'
  printf '%s\n' "$x" | grep -qF -- 'cost-report.sh --overhead --project <project> --summary'
}

# #738: item 7 sets the plan's estimate beside step 6's actuals.
_item7() {
  awk '/^7\. \*\*Estimate vs actual\.\*\*/ { f = 1; print; next } f && (/^[0-9]+\. \*\*/ || /^## /) { exit } f { print }' "$SKILL/SKILL.md"
}
_norm() { tr '\n' ' ' | tr -s ' '; }
PE_FIX="$BATS_TEST_DIRNAME/fixtures/plan-estimate"
PE_NOTE='interim: actuals stop at the impact step and count only the transcripts cost-report read'

@test "core-impact item 7 runs plan-estimate --impact-line on the issue's plan (#738)" {
  cmd="$(_item7 | awk '/plan-estimate\.sh/ { print; exit }' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
  # shellcheck disable=SC2016
  [ "$cmd" = 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/plan-estimate.sh" --impact-line "$ISSUE_DIR/imPlan.md"' ]
  dir="$BATS_TEST_TMPDIR/issue dir*"
  mkdir -p "$dir"
  cp "$PE_FIX/confirmed-changed.md" "$dir/imPlan.md"
  run env CLAUDE_PLUGIN_ROOT="$BATS_TEST_DIRNAME/.." ISSUE_DIR="$dir" bash -c "$cmd"
  [ "$status" -eq 0 ]
  [ "$output" = "- Estimate vs actual (interim): agent time est 4-6h vs actual <agent wall>; tokens est 10-14M vs actual <cost> [estimate confirmed, changed from scope; $PE_NOTE]" ]
}

@test "core-impact item 7 names every printed form and the slot rule (#738)" {
  x="$(_item7 | _norm)"
  for s in '- Estimate vs actual (interim): no structured estimate' 'not measured (<reason>)' '<agent wall>' '<cost>' 'agent wall' 'input-token equivalents' 'unattributed'; do
    printf '%s\n' "$x" | grep -qF -- "$s" || { echo "missing: $s"; false; }
  done
  run bash "$BATS_TEST_DIRNAME/../scripts/plan-estimate.sh" --impact-line "$PE_FIX/legacy-prose.md"
  [ "$status" -eq 1 ]
  printf '%s\n' "$x" | grep -qF -- "$output" || { echo "item 7 lacks the reader's absent line: $output"; false; }
  run bash "$BATS_TEST_DIRNAME/../scripts/plan-estimate.sh" --impact-line "$PE_FIX/near-miss.md"
  [ "$status" -eq 3 ]
  case "$output" in "- Estimate vs actual (interim): not measured ("*) ;; *) false ;; esac
}

@test "core-impact output example carries the comparison line the reader prints (#738)" {
  block="$(awk '/^## Output format/ { f = 1; next } f && /^## Halt and ask/ { exit } f' "$SKILL/SKILL.md" | _norm)"
  printf '%s\n' "$block" | grep -qF -- 'agent wall 2.41h'
  printf '%s\n' "$block" | grep -qF -- '12.4M input-token equivalents'
  line="$(bash "$BATS_TEST_DIRNAME/../scripts/plan-estimate.sh" --impact-line "$PE_FIX/confirmed-changed.md")"
  filled="${line/<agent wall>/agent wall 2.41h}"
  filled="${filled/<cost>/12.4M input-token equivalents}"
  printf '%s\n' "$block" | grep -qF -- "$filled" || { echo "missing filled line: $filled"; false; }
  printf '%s\n' "$block" | grep -qF -- '- Estimate vs actual (interim): no structured estimate'
  printf '%s\n' "$block" | grep -qF -- '- Estimate vs actual (interim): not measured (<reason>)'
}

@test "core-impact item 7 records a failed reader as not measured (#738)" {
  x="$(_item7 | _norm)"
  for s in 'plan-estimate failed: exit <N>' 'Workflow cost not measured' 'Workflow time not measured'; do
    printf '%s\n' "$x" | grep -qF -- "$s" || { echo "missing: $s"; false; }
  done
}

# #1229: step 6 reads only sessions written since the issue began.
_item6() {
  awk '/^6\. \*\*Workflow cost\.\*\*/ { f = 1; print; next } f && (/^[0-9]+\. \*\*/ || /^## /) { exit } f { print }' "$SKILL/SKILL.md"
}

@test "core-impact step 6 passes --since <created> from issue.md's Created line (#1229)" {
  cmd="$(awk '/^6\. \*\*Workflow cost\.\*\*/ { f = 1 } f && /cost-report\.sh/ { print; exit }' "$SKILL/SKILL.md")"
  [ -n "$cmd" ]
  printf '%s\n' "$cmd" | grep -qF -- '--since <created>'
  printf '%s\n' "$cmd" | grep -qF -- '--project <project>'
  printf '%s\n' "$cmd" | grep -qF -- '--issue <Issue-N>'
  printf '%s\n' "$cmd" | grep -qF -- '--time'
  x="$(_item6 | _norm)"
  printf '%s\n' "$x" | grep -qF -- '- Created:'
  printf '%s\n' "$x" | grep -qF -- 'cost-report: since <created>: N session(s) not read'
  printf '%s\n' "$x" | grep -qF -- 'exits with 2'
  printf '%s\n' "$x" | grep -qF -- '- Workflow cost window: --since <created> (N session(s) not read)'
  printf '%s\n' "$x" | grep -qF -- '- Workflow cost window: every session (issue.md has no Created date)'
  printf '%s\n' "$x" | grep -qF -- '- Workflow cost window: every session (--since run exited 2: <last stderr line>)'
  # The fallback keys on the exit code alone, never on stderr prose.
  [[ "$x" != *'argument --since'* ]]
}

@test "core-impact step 6 takes <created> only from a well-formed header line, never on the disk backend (#1229)" {
  x="$(_item6 | _norm)"
  # Only the header's line, and only a value of the anchor's form, reaches the shell.
  printf '%s\n' "$x" | grep -qF -- 'above its first `---`'
  printf '%s\n' "$x" | grep -qF -- 'YYYY-MM-DD'
  printf '%s\n' "$x" | grep -qF -- 'any other value'
  # The disk backend can date Created from a file's last change, so it is no lower bound.
  printf '%s\n' "$x" | grep -qF -- 'issue backend is `disk`'
  printf '%s\n' "$x" | grep -qF -- '- Workflow cost window: every session (disk backend)'
}

@test "impact command and cost-report wrapper name --since (#1229)" {
  grep -qF -- '--summary --time --since <created>' "$BATS_TEST_DIRNAME/../commands/impact.md"
  grep -qF -- '[--since <date-or-time>]' "$BATS_TEST_DIRNAME/../scripts/cost-report.sh"
  grep -qF -- 'busy by kind' "$BATS_TEST_DIRNAME/../scripts/cost-report.sh"
}

# #1167: step 6 records the busy by kind line beside the time line, in every case.
@test "core-impact step 6 records the busy by kind line in every case (#1167)" {
  x="$(_item6 | _norm)"
  for s in \
    '`<project>/<Issue-N> busy by kind: …`' \
    '`(no project)/<Issue-N> busy by kind: …`' \
    '- Workflow busy by kind: <line>' \
    "- Workflow busy by kind (unattributed to a project, may include other projects' work): <line>" \
    '- Workflow busy by kind: not measured (<reason>)' \
    'after the last `- Workflow busy by kind` line'; do
    printf '%s\n' "$x" | grep -qF -- "$s" || { echo "missing: $s"; return 1; }
  done
}

KIND_RE='busy by kind: model [0-9]+\.[0-9]{2}h \(main [0-9]+\.[0-9]{2}h, subagents [0-9]+\.[0-9]{2}h\), tests [0-9]+\.[0-9]{2}h, ci [0-9]+\.[0-9]{2}h, devagent [0-9]+\.[0-9]{2}h, git [0-9]+\.[0-9]{2}h, agents [0-9]+\.[0-9]{2}h, other [0-9]+\.[0-9]{2}h$'

@test "core-impact output example carries a busy by kind line in the printed shape (#1167)" {
  block="$(awk '/^## Output format/ { f = 1; next } f && /^## Halt and ask/ { exit } f' "$SKILL/SKILL.md")"
  printf '%s\n' "$block" | grep -qE -- "^- Workflow busy by kind: [^ ]+ $KIND_RE"
  # The same shape is what cost-report prints for an attributed pair.
  d="$BATS_TEST_TMPDIR/t"
  mkdir -p "$d"
  {
    printf '%s\n' '{"type": "user", "message": {"content": "<command-name>/devagent:pull</command-name>\n<command-args>alpha 5</command-args>"}, "timestamp": "2026-10-01T00:00:00.000Z", "uuid": "00000000-0000-0000-0000-000000000001"}'
    printf '%s\n' '{"type": "assistant", "message": {"id": "m1", "usage": {"input_tokens": 10}, "stop_reason": "end_turn", "content": [{"type": "text", "text": "ok"}]}, "timestamp": "2026-10-01T00:02:00.000Z", "uuid": "00000000-0000-0000-0000-000000000002"}'
  } > "$d/s.jsonl"
  run bash "$BATS_TEST_DIRNAME/../scripts/cost-report.sh" --transcripts "$d" --summary --time
  [ "$status" -eq 0 ]
  line="$(printf '%s\n' "$output" | grep -F 'alpha/Issue-5 busy by kind: ')"
  printf '%s\n' "$line" | grep -qE -- "^[^ ]+ $KIND_RE"
}
