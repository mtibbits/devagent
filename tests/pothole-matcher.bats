#!/usr/bin/env bats
# #1358: agents/pothole-matcher.md against the real scripts/pothole-pages.sh, so that
# the forms the agent is shown are the forms the check takes. Its frontmatter is
# pinned in tests/agents.bats and its size in tests/prompt-size-canary.bats.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load lib/_helpers

setup() {
  setup_phase9_env
  AGENT="$DEVAGENT_REPO_ROOT/agents/pothole-matcher.md"
  PP="$DEVAGENT_REPO_ROOT/scripts/pothole-pages.sh"
  printf '# An issue\n' > "$TEST_TMP/issue.md"
  printf '# A plan\n' > "$TEST_TMP/plan.md"
  # Three entries on two pages.
  python3 -c 'for i in range(3): print(f"- made-up trap {i} " + "x" * 12000)' > "$TEST_TMP/reg.md"
  local out
  out="$(bash "$PP" write testproj Issue-7 --for improve --register "$TEST_TMP/reg.md" \
    --issue "$TEST_TMP/issue.md" --plan "$TEST_TMP/plan.md")"
  RUN="$(sed -n 's/^run=//p' <<<"$out")"
  DIR="$DA_HOME/state/pothole-pages/$RUN"
}
teardown() { teardown_phase9_env; }

# _filled <form>: the form, which the agent file shows as an indented line, with this run's values.
_filled() {
  grep -qxF -- "    $1" "$AGENT" || { echo "the agent file does not show: $1" >&2; return 1; }
  local ids codes
  ids="$(cat "$DIR"/page-*.md | sed -n 's/^- \[\([^]]*\)\].*/\1/p' | head -n 2 | paste -sd' ' -)"
  codes="$(for f in "$DIR"/page-*.md; do tail -n 1 "$f" | awk '{print $NF}'; done | paste -sd' ' -)"
  sed -e 's/<M>/2/' -e "s/<id> <id> …/$ids/" -e 's/<K>/2/' -e "s/<code> <code> …/$codes/" \
    -e 's/<i>/2/' -e 's/<why>/the result was cut/' <<<"$1"
}

@test "#1358 the reply forms in the agent file pass the real check" {
  local line
  line="$(_filled 'FAILED page <i>: <why>')"
  run --separate-stderr bash "$PP" check "$RUN" "$line"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"refused (failed): page 2: the result was cut"* ]]
  line="$(_filled 'matched <M> <id> <id> … pages <K> <code> <code> …')"
  run --separate-stderr bash "$PP" check "$RUN" "$line"
  [ "$status" -eq 0 ] || { echo "$line: $stderr" >&2; false; }
  [ "${lines[0]}" = "matched=2 of 3" ]
}

@test "#1358 the no-match form in the agent file passes the real check" {
  local line; line="$(_filled 'matched 0 pages <K> <code> <code> …')"
  run --separate-stderr bash "$PP" check "$RUN" "$line"
  [ "$status" -eq 0 ] || { echo "$line: $stderr" >&2; false; }
  [ "${lines[0]}" = "matched=0 of 3" ]
}

@test "#1358 the agent names the files write makes" {
  local f
  for f in issue.md plan.md page-01.md; do
    grep -qF "\`$f\`" "$AGENT" || { echo "the agent file does not name $f" >&2; false; }
    [ -s "$DIR/$f" ]
  done
  # and no other markdown file
  run bash -c 'grep -o "\`[a-z0-9-]*\.md\`" "$1" | sort -u | tr -d "\`" | paste -sd" "' _ "$AGENT"
  [ "$output" = "issue.md page-01.md plan.md" ]
}

@test "#1358 the agent numbers its lines, so that the count is read off and not counted" {
  # Asked for a bare count, the matcher was one or two off at about 95 entries (dry run).
  grep -qxF '    <n> | <id> | <the situation that fits, at most 15 words> | <what it fires on>' "$AGENT"
  grep -qF '`<M>` is the number of the last of those lines' "$AGENT"
}
