# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154  # the variables are read by the bats files that load this helper; $status and $output are set by bats `run`
# tests/helpers/improve-rounds.bash — #929, #1355: improve's loop as the session
# plays it from commands/improve.md: the toy issue, the reports, and one helper
# per step of the loop. Loaded, after lib/bats-helpers and lib/hold-fixture, by
# tests/improve-rounds.bats and tests/improve-register-stop.bats.
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hermetic-env.bash"   # idempotent (#322, #338)

setup() {
  setup_tmp_devagent_home
  _toy
  unset DEVAGENT_UNATTENDED
  printf '%s\n' '# Plan' '' '## Tasks' '' '### Task 2' '' '- the copy' '' '## Scope evaluation' '' 'ok' > "$D/imPlan.md"
  export DEVAGENT_DATE_OVERRIDE=2026-12-12
  TODAY="$DEVAGENT_DATE_OVERRIDE"
  mkdir -p "$D/analysis"
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"

# _items <n> <word>: n top-level list items.
_items() { local i; for ((i = 1; i <= $1; i++)); do printf -- '- %s %s: Task 2 breaks here\n' "$2" "$i"; done; }

# _rep <file> <ctx> <B> [<ledger line>...]: a checker report with B bugs; with
# ledger lines it is a re-check's. A first run's report holds the pothole
# register line (#1355); REG replaces it, and REG=none leaves it out.
_rep() {
  local f="$1" ctx="$2" b="$3" reg
  shift 3
  if [ "$#" -gt 0 ]; then reg="${REG-none}"; else reg="${REG-Pothole register: read whole, 3 entries}"; fi
  {
    printf 'context: %s\nmodel: fable (per-issue)\n\n# Improve findings\n\n## Summary\n%s bugs, 1 side-effect, 1 ambiguity\n' "$ctx" "$b"
    if [ "$reg" != none ]; then printf '%s\n' "$reg"; fi
    echo
    if [ "$#" -gt 0 ]; then printf '%s\n' '## Previous bugs' "$@" ''; fi
    echo '### Bugs'; _items "$b" bug; echo
    echo '### Unintended side effects'; _items 1 effect; echo
    echo '### Ambiguities'; _items 1 question
  } > "$f"
}

# _adopt <run> <ctx> <kind> [<prev>]: steps 6 (adopt) and 8's input, as
# written: the staging name, the lint in the run's context, then redraft.sh
# --adopt pass|reject. On a pass it sets BUGS from the lint's bugs= and
# REG_TOKEN to the rest of its line: register=partial (#1355), or empty. Returns the lint's status.
_adopt() {
  local run="$1" ctx="$2" kind="$3" prev="${4-}" c rc=0 out
  c="$D/analysis/$TODAY-improve-run$run.candidate.md"
  local -a pv=()
  if [ -n "$prev" ]; then pv=(--prev "$prev"); fi
  out="$("$S/dispatch-lint.sh" "$c" "$ctx" --class improve --kind "$kind" "${pv[@]}" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    BUGS="${out%% *}" BUGS="${BUGS#bugs=}" REG_TOKEN=""
    if [[ "$out" == *' '* ]]; then REG_TOKEN="${out#* }"; fi
    "$S/redraft.sh" toy Issue-7 --adopt "$c" "$run" pass > /dev/null
  elif [ "$rc" -eq 1 ]; then
    "$S/redraft.sh" toy Issue-7 --adopt "$c" "$run" reject > /dev/null
  fi
  return "$rc"
}

# _record <B>: step 8: tripped when B is over ten. Leaves record's output and
# status in output/status.
_record() {
  local o=--clean
  if [ "$1" -gt 10 ]; then o=--tripped; fi
  run --separate-stderr "$S/checklist-round.sh" "$D" improve record "$o" --note "$1 bugs"
}

_status() { run --separate-stderr "$S/checklist-round.sh" "$D" improve status; }

# _fix <text>: a Task rewrite (changes the improve subject).
_fix() { sed -i "s/^- the copy.*/- the copy, $1/" "$D/imPlan.md"; }

# _f7b: the at-once question (F7b) at $BATS_TEST_TMPDIR/q.md.
_f7b() {
  cat > "$BATS_TEST_TMPDIR/q.md" <<Q
## Question

Improve run 1 found 2 bugs that only an AC change can resolve. Apply the stated change?

## Impediment

Bugs 1 and 2 need AC3 to allow a second artifact.

## Options

- \`a\` (recommended) Apply the stated AC or scope change and continue.
- \`b\` Abort improve.

## Evidence

analysis/$TODAY-improve-run1.md
Q
}

# _hold [<rc>]: hold.sh, unattended, on $BATS_TEST_TMPDIR/q.md.
_hold() {
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step improve --reason "improve needs the operator" --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq "${1:-0}" ] || { echo "hold rc=$status out=$output" >&2; return 1; }
}

# _answer <args...>: answer.sh as the operator (marker unset).
_answer() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/answer.sh" "$@"; }

# _door: the step's door.
_door() { run --separate-stderr "$S/answer-for-step.sh" toy Issue-7 improve --blocking; }

# _acted <NN> <option> [<suffix>]: the acted-on entry, by the reference's template.
_acted() { "$S/checklist-log.sh" "$D" improve "acted on question $1 ($2)${3:+ $3}"; }
