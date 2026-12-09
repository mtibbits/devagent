# shellcheck shell=bash
# tests/fixtures/answer/probe-tag.sh — #964: the test-only option tag `probe`
# for tests/answer.bats and tests/answer-flow.bats. A test appends it to a
# COPIED tree's scripts/lib/question-actions.sh; production registers `grant`
# alone (#965).
# Its check accepts only the value `ok`, and refuses even that while
# PROBE_REFUSE is set. Its perform fails while PROBE_FAIL is set, and otherwise
# appends one line to $PROBE_LOG on EVERY call — deliberately NOT idempotent,
# so a test sees the registry's once-per-question rule, not the perform's own.
_answer_probe_check() { [[ "$1" == ok && -z "${PROBE_REFUSE:-}" ]]; }
_answer_probe_perform() {
  [[ -z "${PROBE_FAIL:-}" ]] || return 1
  printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" >> "${PROBE_LOG:?PROBE_LOG unset}"
}
question_action_register probe _answer_probe_check _answer_probe_perform
