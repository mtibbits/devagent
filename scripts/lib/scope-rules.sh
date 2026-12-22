#!/usr/bin/env bash
# scripts/lib/scope-rules.sh — #1318: which split rules the operator waived for
# an issue (spec §13.9). Source question-actions.sh first.
# shellcheck shell=bash

# scope_waivers <issue-dir>: one `<rule>=<record>` line, the record's path
# relative to <issue-dir>, per rule each waiver covers, oldest record first.
#
# A waiver is an answered blocking `scope` record under questions/, whatever its
# age: its state is `done`, its `Option:` is `keep-whole` and its `By:` is one of
# the two values answer.sh writes. It covers the rules its `Reason:` names as
# fired; one that names none gives `none=<record>`, so the door can say that the
# operator's answer has no effect. Every record is scanned, so a newer answer to
# another scope question hides nothing. checklist.md is never read: a log line is no waiver.
# Returns 1 when the questions cannot be listed: "cannot tell" is never "none".
scope_waivers() {
  local d="$1" list state step kind path by reason rule hit
  list="$(question_list "$d")" || return 1
  while IFS=$'\t' read -r state _ step kind path; do
    [[ "$state" == "done" && "$step" == scope && "$kind" == blocking && "${path##*/}" != STUCK ]] || continue
    [[ "$(question_answer_value "$path" Option)" == keep-whole ]] || continue
    by="$(question_answer_value "$path" By)"
    [[ "$by" == operator || "$by" == "in session" ]] || continue
    # scope-rules.py's line: `scope: R1 fired, …[; R2 fired, …]`.
    reason="$(question_reason "$path")" || reason=""
    hit=0
    for rule in R1 R2; do
      [[ "$reason" == "scope: "* && "; ${reason#scope: }" == *"; $rule fired, "* ]] || continue
      hit=1
      printf '%s=%s\n' "$rule" "${path#"${d%/}/"}"
    done
    (( hit )) || printf 'none=%s\n' "${path#"${d%/}/"}"
  done <<< "$list"
  return 0
}
