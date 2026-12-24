# tests/lib/step-questions.bash — #1339, #1340: the harness of the files that
# test a step's documented questions (tests/step-questions.bats,
# tests/closeout-questions.bats). It reads the documents under $R and runs the
# scripts under $S. The loading file loads lib/bats-helpers, lib/hold-fixture and
# lib/rounds-docs first, and defines:
#   _Q               one row per question,
#                    `<step>|<marker in commands/<step>.md>|<option ids in order>|<an Evidence line>`;
#                    the first id is the recommended one
#   _option_scripts  <step> <id>: the scripts, other than `stop`'s, that the
#                    option names accept the call from the resumed step
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034,SC2154  # literal backticks; read by the loading file; set by bats `run`
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

R="$PLUGIN_ROOT"
S="$R/scripts"
OQF="$R/skills/next/references/operator-questions.md"
RULE='## Every halt is an Ask or a Stop (#1339)'

# _stuck_lines: the rule's two checklist-stuck.sh lines, the unattended Stop first.
_stuck_lines() { _section "$OQF" "$RULE" | grep -E '^ +bash .*checklist-stuck\.sh' | sed -E 's/^ +//'; }

# _q_rows [<step>]: the rows of _Q, or those of one step.
_q_rows() {
  local r
  for r in "${_Q[@]}"; do
    [[ -n "${1:-}" && "${r%%|*}" != "$1" ]] || printf '%s\n' "$r"
  done
}

# _q_doc <step> <marker> <file>: the documented question block, written to <file>.
_q_doc() { _block "$R/commands/$1.md" "$2" > "$3"; }

# _check_questions <count>: each row of _Q has its options in the documented
# order, exactly one recommended option, the first, a block hold.sh accepts and
# its Evidence line; and _Q has exactly <count> rows.
_check_questions() {
  local step marker ids ev got f="$BATS_TEST_TMPDIR/q.md" n=0
  while IFS='|' read -r step marker ids ev; do
    n=$((n + 1))
    _q_doc "$step" "$marker" "$f"
    got="$(sed -nE 's/^- `([a-z0-9-]+)` .*/\1/p' "$f" | tr '\n' ' ')"
    [ "$got" = "$ids " ] || { echo "$step, $marker: options '$got', want '$ids '" >&2; return 1; }
    [ "$(grep -cE '^- `[a-z0-9-]+` \(recommended\) ' "$f")" -eq 1 ] || { echo "$step, $marker: not one recommended" >&2; return 1; }
    grep -qE "^- \`${ids%% *}\` \(recommended\) " "$f" || { echo "$step, $marker: the first is not recommended" >&2; return 1; }
    run _validate "$f" "$step"
    [ "$status" -eq 0 ] || { echo "$step, $marker: rc=$status out=$output" >&2; return 1; }
    _section "$f" '## Evidence' | grep -qxF -- "$ev" \
      || { echo "$step, $marker: no Evidence line '$ev'" >&2; return 1; }
  done < <(_q_rows)
  [ "$n" -eq "$1" ] || { echo "$n questions checked, want $1" >&2; return 1; }
  [ "${#_Q[@]}" -eq "$1" ] || { echo "_Q has ${#_Q[@]} rows, want $1" >&2; return 1; }
}

# _at <step>: project toy on a standard checklist with <step> current.
_at() {
  rm -rf "${BATS_TEST_TMPDIR:?}/devdoc"
  _toy
  rm -f "$CK"
  "$S/checklist-init.sh" --project toy "$D" > /dev/null
  local n
  n="$(sed -nE "s/^- \[.\] +([0-9]+)\. $1\$/\1/p" "$CK")"
  [ -n "$n" ]
  awk -v n="$n" '/^- \[ \] +[0-9]+\. / && $4 + 0 < n {sub(/\[ \]/, "[x]")} {print}' "$CK" > "$CK.new"
  mv "$CK.new" "$CK"
  printf '# Plan\n' > "$D/imPlan.md"
}

# _row <step>: the glyph of its row.
_row() { sed -nE "s/^- \[(.)\] +[0-9]+\. $1\$/\1/p" "$CK"; }

_door() { run "$S/answer-for-step.sh" toy Issue-7 "$1" --blocking; }

# _answered <step> <marker> <id>: the step, held unattended on that question,
# answered and resumed: the door returns the answer.
_answered() {
  local f="$BATS_TEST_TMPDIR/q.md"
  _q_doc "$1" "$2" "$f"
  export CLAUDE_PLUGIN_ROOT="$R"
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step "$1" --reason "r" --question-file "$f"
  [ "$status" -eq 0 ] || { echo "$1 $3: hold rc=$status $output" >&2; return 1; }
  [ "$(_row "$1")" = '?' ] || { echo "$1 $3: held, its row is [$(_row "$1")]" >&2; return 1; }
  grep -q '^Kind: *question$' "$D/STUCK" || { echo "$1 $3: STUCK is no question" >&2; return 1; }
  run "$S/answer.sh" toy Issue-7 01 "$3"
  [ "$status" -eq 0 ] || { echo "$1 $3: answer rc=$status $output" >&2; return 1; }
  run "$S/resume.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "$1 $3: resume rc=$status $output" >&2; return 1; }
  _door "$1"
  [ "$status" -eq 0 ] && [ "$output" = "$D/questions/01-$1.md"$'\t'"$3" ] \
    || { echo "$1 $3: door rc=$status $output" >&2; return 1; }
}

# _cycle <step>: every option of every question of <step>, unattended: held,
# answered, returned until the acted-on entry is logged, and not after it.
# `stop` then marks the step, and unstuck lets the step ask again.
_cycle() {
  local step="$1" s marker ids ev id f="$BATS_TEST_TMPDIR/q.md" rec line n=0
  line="$(_stuck_lines | sed -n 2p)"
  line="${line//<step>/$step}"; line="${line//<project>/toy}"; line="${line//<NN>/01}"
  while IFS='|' read -r s marker ids ev; do
    for id in $ids; do
      n=$((n + 1))
      _at "$step"
      _answered "$step" "$marker" "$id"
      # Read, and not yet acted on: the door returns it again.
      rec="$D/questions/01-$step.md"
      _door "$step"; [ "$output" = "$rec"$'\t'"$id" ]
      _option_scripts "$step" "$id"
      if [ "$id" = stop ]; then
        ISSUE_DIR="$D" run bash -c "$line"
        [ "$status" -eq 0 ] || { echo "$step stop: rc=$status $output" >&2; return 1; }
        [ "$(_row "$step")" = '!' ]
      fi
      "$S/checklist-log.sh" "$D" "$step" "acted on question 01 ($id)" > /dev/null
      _door "$step"; [ "$status" -eq 0 ]; [ -z "$output" ]
      if [ "$id" = stop ]; then
        run "$S/unstuck.sh" toy
        [ "$status" -eq 0 ] || { echo "$step unstuck: rc=$status $output" >&2; return 1; }
        DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step "$step" --reason "r" --question-file "$f"
        [ "$status" -eq 0 ] || { echo "$step asks again: rc=$status $output" >&2; return 1; }
      fi
    done
  done < <(_q_rows "$step")
  [ "$n" -gt 0 ] || { echo "no question of $step in _Q" >&2; return 1; }
  # Interactive: the open record, and nothing held. Once a step, with its last question.
  _at "$step"
  run "$S/hold.sh" toy Issue-7 --step "$step" --reason "r" --question-file "$f"
  [ "$status" -eq 3 ]
  [ "$output" = "$D/questions/01-$step.md" ]
  [ ! -e "$D/STUCK" ]
}

# _check_skips <file>...: the Skipping policy of each file, a path under $R,
# says that the step does not ask to be skipped, and no file asks.
_check_skips() {
  local f p
  for f in "$@"; do
    p="$(_section "$R/$f" '## Skipping policy' | _flat)"
    _in "$f, Skipping policy" "$p" 'does not ask to be skipped, in either mode: it runs.' \
      'then mark it `[-]` and log the note.'
    _lacks "$R/$f" 'surface skip requests' 'surface the skip request' 'skipped?'
  done
}
