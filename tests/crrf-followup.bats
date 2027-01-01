#!/usr/bin/env bats
# bats file_tags=gitbash
# #928: crrf's follow-up mode from start to end. A driver follows `next` as the
# page says, with the page's own command lines and question table and the real
# crrf-run.sh, hold.sh, answer.sh and file.sh; the red-team, the writer and the
# reviser are scripted. This proves the loop on disk, not what a model does
# with the page: evals/ has the crrf-followup-* cases for that.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/capture-fixture'
load 'lib/file-gate-fixture'
load 'lib/crrf-fixture'
load 'lib/rounds-docs'

setup() {
  _crrf_setup
  PAGE="$PLUGIN_ROOT/commands/crrf.md"
  SECTION="$BATS_TEST_TMPDIR/section"
  _section "$PAGE" '## Follow-up mode' > "$SECTION"
  VERDICTS="$BATS_TEST_TMPDIR/verdicts"
  export CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" DEVAGENT_UNATTENDED=1
}
teardown() { teardown_tmp_devagent_home; }

# _call <words>: run the section's one command line that holds these words, with
# <run>, <case> and <nn> from RUN, WHY and NN. Its exit is the command's.
_call() {
  local line
  line="$(grep -E '^ +bash "' "$SECTION" | grep -F -- "$1" | sed 's/^ *//')"
  [ "$(grep -c . <<<"$line")" -eq 1 ] || { echo "not one line for '$1': $line" >&2; return 99; }
  line="${line//<project>/toy}" line="${line//<slug>/$SLUG}" line="${line//r<N>/$RUN}"
  line="${line//<NN>/$NN}" line="${line//<file>/$BATS_TEST_TMPDIR/q.md}" line="${line//<case>/$WHY}"
  [[ "$line" != *'<'* ]] || { echo "a placeholder is left: $line" >&2; return 99; }
  eval "$line"
}

# _options <case> [no-drop]: the option lines the page gives for this case.
_options() {
  local ids id text mark=' (recommended)'
  ids="$(grep -F "\`$1\`" "$SECTION" | grep '^|' | cut -d'|' -f3 | grep -oE '`[a-z-]+`' | tr -d '`')"
  [ -n "$ids" ] || { echo "no options for $1" >&2; return 1; }
  [ "${2:-}" != no-drop ] || ids="$(grep -vx drop <<<"$ids")"
  if [ "${ST[verdict]}" != ship ] && [ "${ST[runs]}" -ge "${ST[allowed]}" ]; then
    ids="$(sed 's/^go-on$/more/' <<<"$ids" | awk '!seen[$0]++')"
  fi
  for id in $ids; do
    text="$(sed -nE "s/^ +- \`$id\` (.*)/\1/p" "$SECTION")"
    [ -n "$text" ] || { echo "no text for $id" >&2; return 1; }
    printf -- '- `%s`%s %s\n' "$id" "$mark" "$text"
    mark=""
  done
}

# _ask <case> [no-drop]: the mode's question; the exit is hold.sh's.
_ask() {
  local opts
  RUN="r${ST[runs]}" WHY="$1"
  [ "$RUN" != r- ] || RUN=r0
  if [ "$1" = no-option ]; then
    # the question that was answered in words, its options as they were
    opts="$(sed -n '/^## Options/,/^## Evidence/ s/^- /- /p' "${ST[record]}")"
  else
    opts="$(_options "$@")" || return 99
  fi
  { printf '%s\n' '## Question' '' "Follow-up idea is held: $1. What now?" '' '## Impediment' '' \
      "Draft: $CAP/draft.md, item FX-1" "Case: $1, $RUN" "Target: ${ST[target]}" 'Finding: the barn has no door.' '' '## Options' ''
    printf '%s\n' "$opts" '' '## Evidence' '' 'redteam.md'; } > "$BATS_TEST_TMPDIR/q.md"
  _call '--reason "follow-up held: <case>"'
}

# _drive [<verdict>…]: one run of the mode. The verdicts are added to the list
# the red-team takes from. KILL names a point where the run ends at once.
_drive() {
  local verdict rc out
  [ $# -eq 0 ] || printf '%s\n' "$@" >> "$VERDICTS"
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    _status || return 1
    case "${ST[next]}" in
      write)
        printf '# Mend the barn door\n\nIt hangs on one hinge.\n\n## Dependencies\nBlocked by: <none, or a list>\n' > "$CAP/draft.md"
        [ "${KILL:-}" != write ] || return 0
        sed -i.bak 's/^Blocked by: .*/Blocked by: none/' "$CAP/draft.md"; rm -f "$CAP/draft.md.bak" ;;
      review)
        verdict="$(head -n 1 "$VERDICTS")"
        [ -n "$verdict" ] || { echo "a red-team run too many, at r${ST[runs]}" >&2; return 1; }
        sed -i.bak 1d "$VERDICTS"; rm -f "$VERDICTS.bak"
        _report "Verdict: $verdict"
        [ "${KILL:-}" != report ] || return 0 ;;
      save) _call 'save --capture' > /dev/null || return 1
        [ "${KILL:-}" != save ] || return 0 ;;
      revise) echo "Round ${ST[runs]}: a second hinge." >> "$CAP/draft.md"
        [ "${KILL:-}" != revise ] || return 0
        # The mode's next act is the review, and the draft has changed.
        ;;
      file)
        rc=0; out="$(_call 'file --capture' 2> "$BATS_TEST_TMPDIR/file.err")" || rc=$?
        [ "${KILL:-}" != file ] || return 0
        case "$rc" in
          0) ;;
          6) case "$out" in
              *result=unknown*) _ask filing-unknown ;;
              *causes=denylist-*)
                sed -nE '/^### One question for a denylist/,/^## 5/ s/^    (- `(fixed|stop)`.*)/\1/p' "$PAGE" > "$BATS_TEST_TMPDIR/opts"
                mapfile -t lines < "$BATS_TEST_TMPDIR/opts"
                [ "${#lines[@]}" -eq 2 ] || return 1
                _opts "${lines[@]}"
                _held "r${ST[runs]}" "leak gate: $(sed -n 's/^causes=//p' <<<"$out")" ;;
              *) _ask file-refused ;;
            esac
            return ;;
          *) echo "file rc=$rc: $(cat "$BATS_TEST_TMPDIR/file.err")" >&2; return 1 ;;
        esac ;;
      hold) _ask "${ST[case]}"; return ;;
      stop) NN="${ST[answer]%% *}" _call --acted; return ;;
      wait | filed | dropped | by-hand) return 0 ;;
      *) echo "no act for next=${ST[next]}" >&2; return 1 ;;
    esac
  done
  echo 'the mode did not end' >&2
  return 1
}

# _reply <option>: the operator answers the question that waits.
_reply() {
  _status && _canswer "$(question_number_of "${ST[record]}")" "$1"
  [ "$status" -eq 0 ] || { echo "answer rc=$status err=$stderr" >&2; return 1; }
}
_runs() { find "$CAP/revisions" -name redteam.md 2> /dev/null | wc -l | tr -d ' '; }
# _told: how many questions the notifications file has told.
_told() { if [ -e "$(NF)" ]; then grep -c '"event": *"notify".*"question": *"' "$(NF)" || true; else echo 0; fi; }

@test "ship at r1 is filed, with no question and no new capture (#928)" {
  _drive ship > /dev/null
  _st_is filed - filed
  [ "${ST[number]}" = 7 ]
  [ "$(_created) $(_runs) $(_told)" = "1 1 0" ]
  [ "$(ls "$DEVDOC/Captures")" = idea ]
  [ ! -e "$CAP/STUCK" ] && [ ! -d "$CAP/questions" ]
}

@test "a draft straight from the template is written first, and only whole (#928)" {
  local t n=0
  for t in "$PLUGIN_ROOT/templates"/issue_template-*.md; do
    cp "$t" "$CAP/draft.md"
    _next_is write - due || { echo "$t" >&2; return 1; }
    n=$((n + 1))
  done
  [ "$n" -ge 5 ]
  KILL="write" _drive
  _next_is write - due
  _drive ship > /dev/null
  _st_is filed - filed
  grep -qx 'Blocked by: none' "$CAP/draft.md"
}

@test "three rounds without ship hold once, and a run with no answer changes nothing (#928)" {
  local before word
  before="$(cat "$CK" "$DA_HOME/state/toy.toml")"
  _drive revise revise revise revise > /dev/null
  [ "$(_runs) $(_created) $(_told)" = "3 0 1" ]
  grep -q "^Step: .*crrf r3" "$CAP/STUCK"
  for word in "$CAP/draft.md" FX-1 no-ship-verdict 'the barn has no door' '`more` (recommended) [grant: crrf +1]'; do
    grep -qF -- "$word" "$CAP/STUCK" || { echo "STUCK lacks $word" >&2; return 1; }
  done
  grep -q idea "$(NF)"
  [ "$(cat "$CK" "$DA_HOME/state/toy.toml")" = "$before" ]
  before="$(_snap)"
  _drive; _drive
  [ "$(_snap)" = "$before" ]
}

@test "more grants one round: ship files, revise holds again at r4 (#928)" {
  local verdict n=0
  for verdict in ship revise; do
    _cap "more$n"; : > "$VERDICTS"
    _earlier 2
    _drive revise > /dev/null
    _reply more
    _drive "$verdict" > /dev/null
    [ "$(_runs)" -eq 4 ]
    if [ "$verdict" = ship ]; then _st_is filed - filed; else _next_is wait - held; grep -q 'crrf r4' "$CAP/STUCK"; fi
    n=$((n + 1))
  done
}

@test "a split at r1 is asked at r1; go-on revises and a later ship files (#928)" {
  _drive split > /dev/null
  grep -q 'crrf r1' "$CAP/STUCK"
  [ "$(_runs)" -eq 1 ]
  _reply go-on
  _drive ship > /dev/null
  _next_is filed - filed
}

@test "a premise that the operator settles at r1 is filed on the same run (#928)" {
  _ran ship; _status
  _ask premise > /dev/null
  grep -q '^- `drop` (recommended)' "$CAP/STUCK"
  _next_is wait - held
  _reply go-on
  _status; [ "${ST[settled]}" = premise ]
  _drive > /dev/null
  [ "$(_created) $(_runs)" = "1 1" ]
}

@test "in a session the record is asked, and no answer leaves one STUCK and one line (#928)" {
  unset DEVAGENT_UNATTENDED
  printf '%s\n' split > "$VERDICTS"
  run _drive
  [ "$status" -eq 3 ]
  [ "${lines[${#lines[@]}-1]}" = "$CAP/questions/01-crrf.md" ]
  [ ! -e "$CAP/STUCK" ]
  _next_is wait - held
  [ "${ST[record]}" = "$CAP/questions/01-crrf.md" ]
  _call --no-ask > /dev/null
  [ -e "$CAP/STUCK" ]
  [ "$(_told)" -eq 1 ]
}

@test "a cause that is fixed costs no new round (#928)" {
  _cfg '' "$ORIGIN"
  _drive ship > /dev/null
  grep -q file-refused "$CAP/STUCK"
  _cfg '' "$ORIGIN" "$OPEN_GATE"
  _reply go-on
  _drive > /dev/null
  [ "$(_created) $(_runs)" = "1 1" ]
  # No tracker to file to: held before any run.
  _cap fork; _cfg 'fork_first = true' "$ORIGIN" "$OPEN_GATE"
  _drive > /dev/null
  grep -q 'no-target' "$CAP/STUCK"
  [ "$(_runs)" -eq 0 ]
  _cfg 'fork_first = true' "$ORIGIN" "$FORK" "$OPEN_GATE"
  _reply go-on
  _drive ship > /dev/null
  _st_is filed - filed
  [ "$(tail -n 1 <(grep '^create ' "$STUB_LOG"))" = 'create me/r' ]
}

@test "denylist: fixed files on the next run; stop ends one run only (#928)" {
  env -u DEVAGENT_UNATTENDED bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" record-denylist --project toy --capture idea
  rm "$FG_LIST"
  _drive ship > /dev/null
  _reply stop
  _drive > /dev/null
  [ ! -e "$CAP/STUCK" ]
  _next_is file - due
  _drive > /dev/null
  _next_is wait - held
  printf '%s\n' "$FG_SENTINEL" > "$FG_LIST"
  _reply fixed
  _drive > /dev/null
  [ "$(_created) $(_runs)" = "1 1" ]
}

@test "drop and by-hand file nothing, however often the mode runs (#928)" {
  local pair
  for pair in 'drop dropped dropped' 'by-hand by-hand held'; do
    _cap "${pair%% *}"; : > "$VERDICTS"
    _drive split > /dev/null
    _reply "${pair%% *}"
    _drive; _drive
    [ "${ST[next]} ${ST[state]}" = "${pair#* }" ]
  done
  [ "$(_created)" -eq 0 ]
  # Filed by hand, outside the mode, which counts no run of a draft given away.
  _report 'Verdict: ship'
  DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_PROJECT=toy DEVAGENT_PERMISSION_PUSH_MR=true \
    bash "$PLUGIN_ROOT/scripts/capture/file.sh" --slug by-hand --target origin > /dev/null 2>&1
  _next_is filed - filed
}

@test "an answer in words is asked again (#928)" {
  _ran split; _answered text r1
  _drive > /dev/null
  _next_is wait - held
  grep -q no-option "$CAP/STUCK"
}

@test "every question of the page is one that hold.sh takes, with and without drop (#928)" {
  local id n=0
  _lib
  ST=([verdict]=ship [runs]=1 [allowed]=3)
  for id in $(grep '^|' "$SECTION" | cut -d'|' -f2 | grep -oE '`[a-z-]+`' | tr -d '`'); do
    [ "$id" != no-option ] || continue   # the options of the question before it
    for drop in '' no-drop; do
      _opts
      _options "$id" $drop > "$BATS_TEST_TMPDIR/opts"
      mapfile -t lines < "$BATS_TEST_TMPDIR/opts"
      _opts "${lines[@]}"
      run question_validate "$BATS_TEST_TMPDIR/q.md" crrf capture
      [ "$status" -eq 0 ] || { echo "$id $drop: $output" >&2; cat "$BATS_TEST_TMPDIR/q.md" >&2; return 1; }
      n=$((n + 1))
    done
  done
  [ "$n" -eq 16 ]
  grep -q '^- `go-on` (recommended)' <<<"$(_options premise no-drop)"
}

@test "the environment that the page derives is enough for deps.sh check (#928)" {
  _status
  printf '# Mend the barn door\n\n## Dependencies\nBlocked by: none\n' > "$CAP/draft.md"
  run env DEVAGENT_DEVDOC_DIR="${ST[dir]%/Captures/"$SLUG"}" \
    bash "$PLUGIN_ROOT/scripts/capture/deps.sh" check --slug "$SLUG"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# ---- a run that ends at any point is taken up again -----------------------------
# In tests/crrf-run.bats: an unstamped report (`save`), a run that ended between
# the mark and the call, and a second `file` after a filing.

@test "crash: before, in and after the copy a run counts once (#928)" {
  local at
  for at in report half save; do
    _cap "$at"; : > "$VERDICTS"
    if [ "$at" = half ]; then KILL="report"; else KILL="$at"; fi
    _drive revise
    [ "$at" != half ] || mkdir -p "$CAP/revisions/r1"
    KILL="" _drive ship > /dev/null
    [ "$(_runs)" -eq 2 ] || { echo "$at: $(_runs) runs" >&2; return 1; }
    _st_is filed - filed
  done
}

@test "crash: half a revise is reviewed (#928)" {
  KILL="revise" _drive revise
  _next_is review - due
  _drive ship > /dev/null
  [ "$(_runs) $(_created)" = "2 1" ]
}

@test "crash: an unfinished answer waits, and its line to finish is printed (#928)" {
  _ran split; _answered go-on r1
  sed -i.bak '/^Done:/d' "$CAP/questions/01-crrf.md"; rm "$CAP/questions/01-crrf.md.bak"
  _drive
  _next_is wait - held
  [ "${ST[record]}" = "$CAP/questions/01-crrf.md" ]
  [[ "$stderr" == *'/devagent:answer toy --capture idea 01 --finish'* ]] || { echo "err=$stderr" >&2; return 1; }
  grep -qF -- '--finish' "$SECTION"
}

@test "crash: a question whose line was not sent waits, and is asked once (#928)" {
  _ran split; _status
  mkdir -p "$(NF)"
  run _ask split-verdict
  [ "$status" -eq 1 ] || { echo "rc=$status $output" >&2; return 1; }
  rmdir "$(NF)"
  _next_is wait - held
  run _ask split-verdict
  [ "$status" -eq 0 ] || { echo "rc=$status $output" >&2; return 1; }
  [ "$(_told)" -eq 1 ]
}

@test "crash: a refusal that was not asked about is tried once more and asked (#928)" {
  _cfg '' "$ORIGIN"
  KILL="file" _drive ship
  [ ! -e "$CAP/STUCK" ]
  _drive > /dev/null
  grep -q file-refused "$CAP/STUCK"
  [ "$(_created) $(_runs) $(_told)" = "0 1 1" ]
}

@test "crash: an issue that may exist is never filed twice (#928)" {
  export STUB_DIES=1
  KILL="file" _drive ship
  _drive > /dev/null
  grep -q filing-unknown "$CAP/STUCK"
  _reply go-on
  # .pending is still there: held again, no second create.
  _drive > /dev/null
  _next_is wait - held
  [ "$(_created)" -eq 1 ]
  # The issue is on the tracker, and the operator writes its number.
  echo 'issue_num = "7"' > "$CAP/filed.toml"
  _canswer 02 go-on
  [ "$status" -eq 0 ]
  _drive
  _st_is filed - filed
  [ "$(_created)" -eq 1 ]
}
