#!/usr/bin/env bats
# tests/halt-entries.bats — #1339: every entry under "## Halt and ask if" in a
# command or a skill starts with `Ask:` or `Stop:`, except in the files listed
# below as not converted yet. _halt_check is the one predicate: the repository
# test and the planted controls all call it.
# Not tagged for Git Bash: it reads documents.

load 'lib/bats-helpers'

setup() { setup_tmp_devagent_home; }
teardown() { teardown_tmp_devagent_home; }

# The files not converted yet. A listed file must still hold an unlabelled
# entry, so a conversion has to shrink this list.
UNCONVERTED=(
  # Left as they are by #1339.
  commands/scope.md commands/improve.md commands/review.md commands/redmr.md commands/preship.md
  skills/core-scope/SKILL.md
)

# _halt_files <root>: the commands and skills under <root> with the section.
_halt_files() {
  (cd "$1" && grep -lxF '## Halt and ask if' commands/*.md skills/*/SKILL.md 2>/dev/null || true)
}

# _halt_entries <file>: `<line number>:<text>` for each non-blank line of the section.
_halt_entries() {
  awk '$0 == "## Halt and ask if" {on = 1; next} on && /^## / {exit} on && NF {print NR ":" $0}' "$1"
}

# _halt_check <root> [<unconverted file>...]: one `<file>:<line>: <problem>` per
# violation; returns 1 when there is any.
_halt_check() {
  local root="$1" f line n text entries unlabelled bad=0 files
  shift
  files="$(_halt_files "$root")"
  for f in "$@"; do
    grep -qxF -- "$f" <<< "$files" \
      || { echo "$f:0: listed, but it has no such section"; bad=1; }
  done
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    entries=0 unlabelled=0
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      n="${line%%:*}" text="${line#*:}"
      [[ "$text" =~ ^[[:space:]] ]] && continue          # a continuation line
      if [[ "$text" =~ ^-\ (Ask|Stop):\ [^\ ] ]]; then
        entries=$((entries + 1))
      else
        unlabelled=$((unlabelled + 1))
        [[ " $* " == *" $f "* ]] || { echo "$f:$n: not an Ask or Stop entry: $text"; bad=1; }
      fi
    done < <(_halt_entries "$root/$f")
    if [[ " $* " == *" $f "* ]]; then
      (( unlabelled )) || { echo "$f:0: converted: remove it from the list"; bad=1; }
    else
      (( entries )) || { echo "$f:0: the section has no entry"; bad=1; }
    fi
  done <<< "$files"
  return "$bad"
}

# _converted: the files with the section that are not listed.
_converted() {
  local f
  while IFS= read -r f; do
    [[ " ${UNCONVERTED[*]} " == *" $f "* ]] || printf '%s\n' "$f"
  done < <(_halt_files "$PLUGIN_ROOT")
}

@test "#1339 every halt entry starts with Ask or Stop, except in the listed files" {
  local n
  n="$(_halt_files "$PLUGIN_ROOT" | grep -c .)"
  [ "$n" -ge 21 ] || { echo "only $n files have the section" >&2; return 1; }
  run _halt_check "$PLUGIN_ROOT" "${UNCONVERTED[@]}"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -z "$output" ]
}

# _tree_with <section body>: a copy of the prompts, made once per test, plus one
# converted command.
_tree_with() {
  T="$BATS_TEST_TMPDIR/t"
  if [ ! -d "$T" ]; then
    mkdir -p "$T"
    cp -r "$PLUGIN_ROOT/commands" "$PLUGIN_ROOT/skills" "$T/"
  fi
  printf '# x\n\n## Halt and ask if\n\n%s\n\n## Skipping policy\n\nNever.\n' "$1" > "$T/commands/zz-probe.md"
}

@test "#1339 the check fails on an unlabelled entry added to a converted file" {
  local ok='- Stop: x is missing. Stop as operator-questions.md says.' c
  _tree_with "$ok"$'\n  - a sub-bullet\n  and more.\n- Ask: which one?'
  run _halt_check "$T" "${UNCONVERTED[@]}"
  [ "$status" -eq 0 ] || { echo "the clean probe: $output" >&2; return 1; }
  for c in '- No label.' '- ask: x' '* Stop: x' 'Prose at column 0.' '- Asks: x' '- Stop:' '-  Stop: x'; do
    _tree_with "$ok"$'\n'"$c"
    run _halt_check "$T" "${UNCONVERTED[@]}"
    [ "$status" -eq 1 ] || { echo "passed: $c" >&2; return 1; }
    [ "$output" = "commands/zz-probe.md:6: not an Ask or Stop entry: $c" ] || { echo "$c: $output" >&2; return 1; }
  done
  _tree_with ''
  run _halt_check "$T" "${UNCONVERTED[@]}"
  [ "$status" -eq 1 ]
  [ "$output" = "commands/zz-probe.md:0: the section has no entry" ]
}

@test "#1339 the check fails on a stale or missing list entry" {
  _tree_with '- Stop: x is missing.'
  run _halt_check "$T" "${UNCONVERTED[@]}" commands/zz-probe.md
  [ "$status" -eq 1 ]
  [ "$output" = "commands/zz-probe.md:0: converted: remove it from the list" ]
  run _halt_check "$T" "${UNCONVERTED[@]}" commands/zz-gone.md commands/zz-probe.md
  [ "$status" -eq 1 ]
  [[ "$output" == *"commands/zz-gone.md:0: listed, but it has no such section"* ]]
}

@test "#1339 every Stop entry of a converted file points to the reference" {
  local f out n=0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    n=$((n + 1))
    # Each entry on one line, its continuation lines joined.
    out="$(_halt_entries "$PLUGIN_ROOT/$f" | sed -E 's/^[0-9]+://' \
      | awk '/^- / {if (e != "") print e; e = $0; next} {e = e " " $0} END {if (e != "") print e}' \
      | grep '^- Stop:' | grep -vF 'operator-questions.md' || true)"
    [ -z "$out" ] || { echo "$f: $out" >&2; return 1; }
  done < <(_converted)
  # The fifteen files that #1339 (seven) and #1340 (eight) convert are a floor.
  [ "$n" -ge 15 ] || { echo "only $n converted files" >&2; return 1; }
}

@test "#1339 a script's failure is a Stop entry of each step, and the answer door's failure is one" {
  local f t
  for f in commands/{draft,prune,tighten,implement,quality}.md skills/core-{prune,tighten}/SKILL.md \
    commands/document.md skills/core-document-actual-work/SKILL.md \
    commands/draftmr.md skills/core-draft-mr/SKILL.md \
    commands/impact.md skills/core-impact/SKILL.md \
    commands/lessonslearned.md skills/core-lessons-learned/SKILL.md; do
    t="$(_halt_entries "$PLUGIN_ROOT/$f" | sed -E 's/^[0-9]+://' | tr -s '[:space:]' ' ')"
    [[ "$t" == *"- Stop: "*"stops on a script's exit"*"its stderr is the reason"* ]] \
      || { echo "$f: no Stop entry for a script's failure" >&2; return 1; }
  done
  for f in commands/{draft,implement,quality}.md skills/core-{prune,tighten}/SKILL.md \
    skills/core-document-actual-work/SKILL.md skills/core-draft-mr/SKILL.md \
    skills/core-impact/SKILL.md skills/core-lessons-learned/SKILL.md; do
    t="$(tr -s '[:space:]' ' ' < "$PLUGIN_ROOT/$f")"
    [[ "$t" == *'--blocking`. Exit 1 or 2 is a Stop (`## Halt and ask if`).'* ]] \
      || { echo "$f: the door's exit 1 or 2 is not a Stop" >&2; return 1; }
  done
}
