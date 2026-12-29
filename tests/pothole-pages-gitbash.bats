#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/pothole-pages-gitbash.bats — #1358: what pothole-pages.sh could get wrong only
# under Git Bash (line ends, path spelling, an argument MSYS rewrites), tagged so CI
# runs it there too. The rest is in tests/pothole-pages.bats.
bats_require_minimum_version 1.5.0
load lib/_helpers

setup() {
  setup_phase9_env
  PP="$DEVAGENT_REPO_ROOT/scripts/pothole-pages.sh"
  printf '# An issue\n' > "$TEST_TMP/issue.md"
  printf '# A plan\n' > "$TEST_TMP/plan.md"
  # One entry with CRLF, one that is not ASCII, one that looks like a path.
  printf '# source: /x\n- a trap\r\n- délta → trap\n- /c/a/path trap\n' > "$TEST_TMP/reg.md"
}
teardown() { teardown_phase9_env; }

@test "#1358 one write and check round trip, LF only, paths the host's python opens" {
  local out run dir page code ids reply
  out="$(bash "$PP" write testproj Issue-7 --for improve --dir "$TEST_TMP/runs" \
    --register "$TEST_TMP/reg.md" --issue "$TEST_TMP/issue.md" --plan "$TEST_TMP/plan.md")"
  [ "$(tr -cd '\r' <<<"$out" | wc -c)" -eq 0 ]
  run="$(sed -n 's/^run=//p' <<<"$out")"
  dir="$(sed -n 's/^prompt=.* Run directory: \(.*\) \. Read .*/\1/p' <<<"$out")"
  page="$dir/page-01.md"
  python3 -c 'import sys; open(sys.argv[1], encoding="utf-8").close()' "$page"
  [ "$(cat "$TEST_TMP/runs/$run"/*.md | tr -cd '\r' | wc -c)" -eq 0 ]
  code="$(tail -n 1 "$page" | awk '{print $NF}')"
  ids="$(sed -n 's/^- \[\([^]]*\)\].*/\1/p' "$page" | paste -sd' ' -)"
  reply="$(bash "$PP" check "$run" "matched 3 $ids pages 1 $code")"
  [ "$(tr -cd '\r' <<<"$reply" | wc -c)" -eq 0 ]
  [ "$(sed -n 1p <<<"$reply")" = "matched=3 of 3" ]
  python3 -X utf8 -c 'import sys
got = open(sys.argv[1], "rb").read().decode()
sys.exit(got != "- a trap\n- d\u00e9lta \u2192 trap\n- /c/a/path trap\n")' \
    "$(sed -n 's/^read=//p' <<<"$reply")"
}

@test "#1358 a refused reply is exit 3 and keeps its reason under Git Bash" {
  local id
  id="$(bash "$PP" write testproj Issue-7 --for draft \
    --register "$TEST_TMP/reg.md" --issue "$TEST_TMP/issue.md" | sed -n 's/^run=//p')"
  run --separate-stderr bash "$PP" check "$id" 'FAILED page 1: /c/a/path was cut'
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [[ "$stderr" == *"refused (failed): page 1: /c/a/path was cut"* ]]
}
