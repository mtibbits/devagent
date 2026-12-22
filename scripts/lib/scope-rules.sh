#!/usr/bin/env bash
# scripts/lib/scope-rules.sh — #1318: which split rules the operator waived for
# an issue (spec §13.9). Source question-actions.sh first.
# shellcheck shell=bash

# The options of a scope question that waive the rules its Reason: names.
SCOPE_WAIVING_OPTIONS=(keep-whole)

# scope_waivers <issue-dir>: set the global map SCOPE_WAIVED, R1 and R2 to the
# record that waives each, as a path relative to <issue-dir> (the newest such
# record). Call it bare, never inside `$( )`: the map would be lost.
#
# A waiver is an answered blocking `scope` record under questions/, whatever its
# age: its state is `done`, its `Option:` is a waiving option and its `By:` is
# one of the two values answer.sh writes. It covers the rules its `Reason:`
# names as fired. Every record is scanned, so a newer answer to another scope
# question hides nothing. checklist.md is never read: a log line is no waiver.
# Returns 1 when the questions cannot be listed: "cannot tell" is never "none".
scope_waivers() {
  local d="$1" list state step kind path opt by reason part
  declare -gA SCOPE_WAIVED=()
  list="$(question_list "$d")" || return 1
  while IFS=$'\t' read -r state _ step kind path; do
    [[ "$state" == "done" && "$step" == scope && "$kind" == blocking && "${path##*/}" != STUCK ]] || continue
    opt="$(question_answer_value "$path" Option)"
    [[ -n "$opt" && " ${SCOPE_WAIVING_OPTIONS[*]} " == *" $opt "* ]] || continue
    by="$(question_answer_value "$path" By)"
    [[ "$by" == operator || "$by" == "in session" ]] || continue
    # scope-rules.py's line: `scope: R1 fired, …[; R2 fired, …]`.
    reason="$(question_reason "$path")" || continue
    [[ "$reason" == "scope: "* ]] || continue
    reason="${reason#scope: }"
    while [[ -n "$reason" ]]; do
      part="${reason%%; *}"
      if [[ "$part" =~ ^(R[12])\ fired,\  ]]; then
        # shellcheck disable=SC2034 # read by scripts/scope-rules.sh
        SCOPE_WAIVED[${BASH_REMATCH[1]}]="${path#"${d%/}/"}"
      fi
      [[ "$reason" == *"; "* ]] || break
      reason="${reason#*; }"
    done
  done <<< "$list"
  return 0
}
