#!/usr/bin/env bash
# tests/fixtures/hold/capture-asker.sh — #965: a caller that asks a capture
# question as a subagent that runs a capture step does, for
# tests/hold-capture.bats.
#
#   capture-asker.sh <scripts-dir> <project> <slug> <question-file>
#
# It runs the question form of hold.sh --capture at step crrf, run r3. On exit
# 3 (the ask) it hands the record back as `ASK: <record path>` and exits 0: the
# session that dispatched it asks the operator. On any other exit it prints
# `hold exit <rc>` and exits <rc>.
rc=0
out="$("$1/hold.sh" "$2" --capture "$3" --step crrf --run r3 --reason "crrf: a question" --question-file "$4")" || rc=$?
if [ "$rc" -eq 3 ]; then
  printf 'ASK: %s\n' "$out"
  exit 0
fi
printf 'hold exit %s\n' "$rc"
exit "$rc"
