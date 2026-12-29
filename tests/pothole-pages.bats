#!/usr/bin/env bats
# #1358: scripts/pothole-pages.sh cuts the resolved pothole register into coded
# pages for the matcher agent, and checks the matcher's result line. The register
# here is made up.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load lib/_helpers
load lib/pothole-run

setup() {
  setup_phase9_env
  PP="$DEVAGENT_REPO_ROOT/scripts/pothole-pages.sh"
  ID="$DEVAGENT_TEST_DEVDOC/Issue-7"
  mkdir -p "$ID" "$DEVAGENT_TEST_DEVDOC/templates"
  printf '# A made-up issue\n\nBody.\n' > "$ID/issue.md"
  printf '# A made-up plan\n\n## Tasks\n- one\n' > "$ID/imPlan.md"
}
teardown() { teardown_phase9_env; }

# _layers: 60 entries in three layers, about 1,200 characters each, so 3 pages.
_layers() {
  export TEMPLATE_PATHS_OVERRIDE_potholes_workflow="$TEST_TMP/wf.md"
  python3 -X utf8 - "$DEVAGENT_PLUGIN_TEMPLATES/potholes.md" "$TEST_TMP/wf.md" \
    "$DEVAGENT_TEST_DEVDOC/templates/potholes.md" <<'PY'
import sys
words = "amber basil cedar délta ember fjord grove hazel inlet jolly → kayak".split()
n = 0
for path, count in zip(sys.argv[1:], (10, 25, 25)):
    out = ["# Made-up layer", "", "Some prose.", "", "## Shared heading"]
    for i in range(count):
        n += 1
        text = f"- made-up trap {n}:"
        while len(text) < 1200:
            text += " " + words[(n * 7 + len(text)) % len(words)]
        out.append(f"{text} (Issue-{n}).")
        if n % 20 == 0:
            out.append(f"  second line of trap {n}")
    out += ["", "## Last heading", ""]
    open(path, "w", encoding="utf-8", newline="\n").write("\n".join(out))
PY
}

_show() { bash "$DEVAGENT_REPO_ROOT/scripts/template.sh" --project testproj show potholes; }

# _write [args]: a run for Issue-7; sets RUN, DIR and OUT.
_write() {
  OUT="$(bash "$PP" write testproj Issue-7 "${@:---for improve}")" || return
  RUN="$(_run_id <<<"$OUT")"
  DIR="$DA_HOME/state/pothole-pages/$RUN"
}
_improve() { _write --for improve "$@"; }

# _codes: the pages' codes in order. _id <n>: the id of the n-th entry.
_codes() { _page_codes "$DIR"; }
_id() { _entry_ids "$DIR" | sed -n "${1}p"; }

# _refused <ids> <line>: exit 3, nothing on stdout, exactly these fault ids.
_refused() {
  local want="$1"
  run --separate-stderr bash "$PP" check "$RUN" "$2"
  [ "$status" -eq 3 ] || { echo "status $status for: $2" >&2; return 1; }
  [ -z "$output" ] || { echo "stdout: $output" >&2; return 1; }
  local got
  got="$(sed -n 's/^pothole-pages: refused (\([a-z-]*\)): ..*/\1/p' <<<"$stderr" | paste -sd' ' -)"
  [ "$got" = "$want" ] || { echo "want <$want> got <$got>: $stderr" >&2; return 1; }
  [ "$(tail -n 1 <<<"$stderr")" = "Start the matcher again once, from write. After a second refusal the pothole check stops." ]
}

@test "#1358 the pages hold every line of the register once, in order" {
  _layers
  _show > "$TEST_TMP/register"
  [ "$(grep -c '^- ' "$TEST_TMP/register")" -eq 60 ]
  _improve
  [ "$(find "$DIR" -name 'page-*.md' | wc -l)" -eq 3 ]
  local f
  for f in "$DIR"/page-*.md; do sed -e '$d' -e 's/^- \[[0-9.]*-[0-9a-f]*\] /- /' "$f"; done > "$TEST_TMP/joined"
  cmp "$TEST_TMP/register" "$TEST_TMP/joined"
  grep -qx 'pages=3 entries=60 register=[0-9a-f]\{12\}' <<<"$OUT"
  # the prompt is one line that names the issue, the directory, the files
  [ "$(grep -c '^prompt=' <<<"$OUT")" -eq 1 ]
  [ "$(wc -l <<<"$OUT")" -eq 3 ]
  local p; p="$(sed -n 's/^prompt=//p' <<<"$OUT")"
  for f in Issue-7 "pothole-pages/$RUN" issue.md plan.md page-01.md page-03.md "3 pages"; do
    [[ "$p" == *"$f"* ]] || { echo "prompt lacks $f: $p" >&2; false; }
  done
  # an entry's id carries its page, its place on the page and its line's sha1
  local first; first="$(grep -m1 '^- ' "$TEST_TMP/register")"
  [ "$(_id 1)" = "01.01-$(printf '%s' "$first" | sha1sum | cut -c1-4)" ]
}

@test "#1358 each page is at most 28,000 characters" {
  local reg="$TEST_TMP/reg.md" n
  _layers; _improve
  for n in 1 2 3; do
    python3 -X utf8 -c 'import sys; sys.exit(len(open(sys.argv[1],encoding="utf-8",newline="").read()) > 28000)' "$DIR/page-0$n.md"
  done
  # A one-line register: "- [01.01-xxxx] " is 13 characters more than "- ", and
  # the trailer "PAGE 1/1 xxxxxxxx" with its newline is 18.
  _fill() { python3 -c 'import sys; print("- " + "a"*(int(sys.argv[1])-3))' "$1" > "$reg"; }
  _fill $((28000 - 18 - 13))
  _improve --register "$reg"
  [ "$(wc -c < "$DIR/page-01.md")" -eq 28000 ]
  [ "$(find "$DIR" -name 'page-*.md' | wc -l)" -eq 1 ]
  # one character more does not fit any page: its line is named, nothing is left
  rm -rf "$DA_HOME/state/pothole-pages" "$DA_HOME/state/pothole-runs"
  { echo '# head'; python3 -c 'print("- " + "a"*(28000-18-13-3+1))'; } > "$reg"
  run --separate-stderr bash "$PP" write testproj Issue-7 --for improve --register "$reg"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"line 2 "* ]]
  [ -z "$(find "$DA_HOME/state/pothole-pages" "$DA_HOME/state/pothole-runs" -type f 2>/dev/null)" ]
  # characters, not bytes: 27,000 two-byte characters fit one page
  python3 -X utf8 -c 'print("- " + "é"*27000)' > "$reg"
  _improve --register "$reg"
  [ "$(find "$DIR" -name 'page-*.md' | wc -l)" -eq 1 ]
}

@test "#1358 a good reply prints the full text from the register" {
  _layers
  _show > "$TEST_TMP/register"
  _improve
  local a b c; a="$(_id 3)"; b="$(_id 20)"; c="$(_id 58)"
  # the register may change after write: the answer is the text the matcher read
  printf '# gone\n' > "$TEST_TMP/wf.md"
  local hash; hash="$(sed -n 's/.*register=//p' <<<"$OUT")"
  run --separate-stderr bash "$PP" check "$RUN" "matched 3 $c $a $b pages 3 $(_codes)"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "${lines[0]}" = "matched=3 of 60" ]
  [ "${lines[1]}" = "read=$DIR/match-01.md" ]
  [ "${lines[2]}" = "line=Pothole register: matched, 3 of 60 entries, every page returned, sha256 $hash" ]
  [ "${#lines[@]}" -eq 3 ]
  # whole entries, in the register's order, the 20th with its second line
  { grep '^- ' "$TEST_TMP/register" | sed -n 3p
    grep '^- ' "$TEST_TMP/register" | sed -n 20p
    echo '  second line of trap 20'
    grep '^- ' "$TEST_TMP/register" | sed -n 58p; } > "$TEST_TMP/want"
  cmp "$TEST_TMP/want" "$DIR/match-01.md"
}

@test "#1358 many matches are split into files of at most 28,000 characters, no entry cut" {
  _layers
  _show | grep '^- \|^  second' > "$TEST_TMP/want"
  _improve
  local ids; ids="$(_entry_ids "$DIR" | paste -sd' ' -)"
  run --separate-stderr bash "$PP" check "$RUN" "matched 60 $ids pages 3 $(_codes)"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "$(grep -c '^read=' <<<"$output")" -eq 3 ]
  sed -n 's/^read=//p' <<<"$output" | while read -r f; do
    python3 -X utf8 -c 'import sys; sys.exit(len(open(sys.argv[1],encoding="utf-8",newline="").read()) > 28000)' "$f"
    cat "$f"
  done > "$TEST_TMP/got"
  cmp "$TEST_TMP/want" "$TEST_TMP/got"
}

@test "#1358 a reply is refused and the fault named" {
  _layers; _improve
  local a b codes c1 c2 c3 old
  old="$(_codes)"; _improve; codes="$(_codes)"
  read -r c1 c2 c3 <<<"$codes"
  a="$(_id 1)"; b="$(_id 30)"
  _refused empty-reply ''
  _refused failed 'FAILED page 2: the Read result was cut'
  [[ "$stderr" == *'the Read result was cut'* ]]
  _refused bad-line "matched 1 $a pages three $codes"
  _refused bad-line "FAILEDx page 2"
  _refused count "matched 3 $a $b pages 3 $codes"
  _refused count "matched 2 $a $b pages 2 $codes"
  _refused missing-code "matched 1 $a pages 3 $c1 $c3"
  [[ "$stderr" == *"page 2"* ]]
  _refused wrong-code "matched 1 $a pages 3 $c1 00000000 $c3"
  [[ "$stderr" == *"page 2"* ]]
  _refused unknown-entry "matched 1 99.01-abcd pages 3 $codes"
  # z is no hex digit; a right place with a wrong hash is a miscopied id
  _refused bad-line "matched 1 ${a%-*}-zzzz pages 3 $codes"
  local flip=0; [[ "$a" == *0 ]] && flip=1
  _refused unknown-entry "matched 1 ${a%?}$flip pages 3 $codes"
  # and so is a right hash on another page
  _refused unknown-entry "matched 1 02.01-${a#*-} pages 3 $codes"
  _refused repeated-entry "matched 2 $a $a pages 3 $codes"
  # an earlier run's codes
  _refused "wrong-code wrong-code wrong-code" "matched 1 $a pages 3 $old"
  # two faults print two lines
  _refused "count wrong-code" "matched 5 $a pages 3 $c1 $c2 00000000"
  # none of these used the run up
  run bash "$PP" check "$RUN" "matched 1 $a pages 3 $codes"
  [ "$status" -eq 0 ]
}

@test "#1358 an id that mixes two entries of a page returns both" {
  # Measured: the matcher at times writes an entry's place with a neighbour's hash.
  _layers; _improve
  _show | grep '^- ' > "$TEST_TMP/all"
  local a b; a="$(_id 3)"; b="$(_id 4)"
  run --separate-stderr bash "$PP" check "$RUN" "matched 2 $(_id 1) ${a%-*}-${b#*-} pages 3 $(_codes)"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "${lines[0]}" = "matched=3 of 60" ]
  [[ "${lines[2]}" == "line=Pothole register: matched, 3 of 60 entries, "* ]]
  cmp <(sed -n '1p;3,4p' "$TEST_TMP/all") "$DIR/match-01.md"
}

@test "#1358 a FAILED reason is cut to safe characters" {
  _layers; _improve
  _refused failed "FAILED page 1: \$(touch x) \`id\` $(printf 'y%.0s' {1..400})"
  local d; d="$(sed -n 's/^pothole-pages: refused (failed): //p' <<<"$stderr")"
  [ "${#d}" -le 200 ]
  [[ "$d" != *[\$\`]* ]]
}

@test "#1358 a missing result line is an empty reply" {
  _layers; _improve
  run --separate-stderr bash "$PP" check "$RUN"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"refused (empty-reply)"* ]]
}

@test "#1358 matched 0 is a good reply" {
  _layers; _improve
  run --separate-stderr bash "$PP" check "$RUN" "matched 0 pages 3 $(_codes)"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "matched=0 of 60" ]
  [[ "${lines[1]}" == "line=Pothole register: matched, 0 of 60 entries, "* ]]
  [ "${#lines[@]}" -eq 2 ]
}

@test "#1358 the plan copy has no section that holds the answers" {
  _layers
  cat > "$ID/imPlan.md" <<'M'
# Plan
## Tasks
keep one
```
## Improvements
keep fenced
```
```an inline span```
## Potholes considered
DROP
### a sub-heading
DROP
## Validation
keep two
## Scope evaluation (revision 2)
DROP
## Improvements
DROP
## Improvements (round 2)
DROP
```
## Tasks
DROP
```
## Definition of done
keep three
M
  _improve
  run grep -c DROP "$DIR/plan.md"
  [ "$output" = 0 ]
  [ "$(grep -c '^keep' "$DIR/plan.md")" -eq 4 ]
  cmp "$ID/issue.md" "$DIR/issue.md"
  # draft gets the issue alone
  _write --for draft
  [ ! -e "$DIR/plan.md" ]
  [ -s "$DIR/issue.md" ]
  [[ "$OUT" != *plan.md* ]]
}

@test "#1358 the codes are not in the run directory but on their own page" {
  _layers; _improve
  local c n=0 first; first="$(_codes)"
  for c in $first; do
    n=$((n + 1))
    [ "$(grep -rl "$c" "$DIR")" = "$DIR/page-0$n.md" ]
    [[ "$OUT" != *"$c"* ]]
  done
  [ "$n" -eq 3 ]
  _improve
  for c in $first; do [[ " $(_codes) " != *" $c "* ]]; done
}

@test "#1358 usage errors" {
  local -a bad
  while IFS='|' read -ra bad; do
    run --separate-stderr bash "$PP" "${bad[@]}"
    [ "$status" -eq 2 ] || { echo "status $status: ${bad[*]}" >&2; false; }
    [ -z "$output" ]
    [[ "$stderr" == *usage:* ]]
  done <<'E'
frobnicate
write
write|testproj|Issue-7
write|testproj|Issue-7|--for
write|testproj|Issue-7|--for|review
write|testproj|Issue-7|--for=improve
write|testproj|Issue-7|--for|improve|--for|draft
write|testproj|Issue-7|--for|improve|--dir|
write|testproj|Issue-7|--for|improve|--bogus|x
write|testproj|Issue-7|--for|draft|--plan|x
write|testproj|7|--for|improve
write|testproj|../Issue-7|--for|improve
write|testproj|Issue-7|extra|--for|improve
check
check|../x|matched 0
check|run|a line|extra
E
  run bash "$PP"
  [ "$status" -eq 2 ]
}

@test "#1358 what cannot be read is exit 1, with nothing on stdout" {
  _layers
  run --separate-stderr bash "$PP" write nosuch Issue-7 --for improve
  [ "$status" -eq 1 ]; [ -z "$output" ]
  run --separate-stderr bash "$PP" check no-such-run 'matched 0 pages 1 00000000'
  [ "$status" -eq 1 ]; [ -z "$output" ]; [[ "$stderr" == *no-such-run* ]]
  mv "$ID/imPlan.md" "$ID/away"
  run --separate-stderr bash "$PP" write testproj Issue-7 --for improve
  [ "$status" -eq 1 ]; [ -z "$output" ]; [[ "$stderr" == *imPlan.md* ]]
  _write --for draft                      # draft needs no plan
  # a register that cannot be resolved, never an empty one
  rm "$DEVAGENT_PLUGIN_TEMPLATES/potholes.md" "$DEVAGENT_TEST_DEVDOC/templates/potholes.md"
  export TEMPLATE_PATHS_OVERRIDE_potholes_workflow="$TEST_TMP/none.md"
  run --separate-stderr bash "$PP" write testproj Issue-7 --for draft
  [ "$status" -eq 1 ]; [ -z "$output" ]; [[ "$stderr" == *register* ]]
  : > "$TEST_TMP/empty"
  run --separate-stderr bash "$PP" write testproj Issue-7 --for draft --register "$TEST_TMP/empty"
  [ "$status" -eq 1 ]; [ -z "$output" ]; [[ "$stderr" == *"no entries"* ]]
}

@test "#1358 the register hash ignores the source lines" {
  local h1 h2 h3
  printf '# source: /one/place\n- a trap\n' > "$TEST_TMP/r1"
  printf '# source: C:/another\n- a trap\n' > "$TEST_TMP/r2"
  printf '# source: /one/place\n- a trip\n' > "$TEST_TMP/r3"
  _improve --register "$TEST_TMP/r1"; h1="${OUT#*register=}"; h1="${h1:0:12}"
  _improve --register "$TEST_TMP/r2"; h2="${OUT#*register=}"; h2="${h2:0:12}"
  _improve --register "$TEST_TMP/r3"; h3="${OUT#*register=}"; h3="${h3:0:12}"
  [ "$h1" = "$h2" ]
  [ "$h1" != "$h3" ]
}

@test "#1358 an accepted check leaves only the match files" {
  _layers; _improve
  local a codes; a="$(_id 2)"; codes="$(_codes)"
  local before; before="$(cd "$DIR" && ls)"
  run bash "$PP" check "$RUN" "matched 9 $a pages 3 $codes"
  [ "$status" -eq 3 ]
  [ "$(cd "$DIR" && ls)" = "$before" ]
  bash "$PP" check "$RUN" "matched 1 $a pages 3 $codes"
  [ "$(cd "$DIR" && ls)" = match-01.md ]
  run grep -rl 'made-up trap' "$DA_HOME/state"
  [ "$output" = "$DIR/match-01.md" ]
  # the run is used up
  run --separate-stderr bash "$PP" check "$RUN" "matched 1 $a pages 3 $codes"
  [ "$status" -eq 1 ]; [ -z "$output" ]
}

@test "#1358 write removes its own runs older than 24 hours, and nothing else" {
  _layers
  local mine="$TEST_TMP/elsewhere" old_dir old_run used_dir used_run young
  _improve --dir "$mine"; old_run="$RUN"; old_dir="$mine/$RUN"; [ -s "$old_dir/page-01.md" ]
  _improve; used_run="$RUN"; used_dir="$DIR"
  bash "$PP" check "$RUN" "matched 1 $(_id 1) pages 3 $(_codes)"
  touch "$old_dir/not-ours"; mkdir "$DA_HOME/state/pothole-pages/stranger"
  # What a write that was killed while it saved its state leaves behind.
  printf '{"codes": [' > "$DA_HOME/state/pothole-runs/killed.json.tmp"
  touch -d '25 hours ago' "$DA_HOME/state/pothole-runs/"*
  printf '{"codes": [' > "$DA_HOME/state/pothole-runs/running.json.tmp"
  _improve; young="$DIR"
  [ ! -e "$used_dir" ]
  [ "$(cd "$old_dir" && ls)" = not-ours ]
  [ ! -e "$DA_HOME/state/pothole-runs/$old_run.json" ]
  [ ! -e "$DA_HOME/state/pothole-runs/$used_run.json" ]
  [ ! -e "$DA_HOME/state/pothole-runs/killed.json.tmp" ]
  [ -e "$DA_HOME/state/pothole-runs/running.json.tmp" ]
  [ -d "$DA_HOME/state/pothole-pages/stranger" ]
  _improve
  [ -s "$young/page-01.md" ]
}

@test "#1358 a write that fails part way leaves nothing behind" {
  _layers
  local runs="$DA_HOME/state/pothole-runs" pages="$DA_HOME/state/pothole-pages" reg="$TEST_TMP/register"
  _show > "$reg"
  # _cut_off <KiB>: a write in which no file may grow past that size.
  _cut_off() {
    run --separate-stderr bash -c 'ulimit -f "$1"; shift; exec bash "$@"' _ "$1" "$PP" write testproj Issue-7 --for improve --register "$reg"
    [ "$status" -eq 1 ] || { echo "status $status at $1 KiB: $stderr" >&2; return 1; }
    [ -z "$output" ] || { echo "stdout: $output" >&2; return 1; }
    [ -n "$stderr" ] || return 1
    [ -z "$(ls -A "$runs")" ] || { ls -A "$runs" >&2; return 1; }
    [ -z "$(ls -A "$pages")" ] || { ls -A "$pages" >&2; return 1; }
  }
  # Control: with room for every file the same write works.
  bash -c 'ulimit -f 2000; exec bash "$@"' _ "$PP" write testproj Issue-7 --for improve --register "$reg"
  rm -r "${runs:?}" "${pages:?}"
  # The pages fit and the run's state, which holds the codes and all entries, is cut off.
  _cut_off 50
  # The state fits and the plan's copy is cut off.
  python3 -c 'print("## Tasks\n" + "- one more step\n" * 40000)' > "$ID/imPlan.md"
  _cut_off 300
}

@test "#1358 the run's files are private" {
  _layers; _improve
  [ "$(stat -c %a "$DIR")" = 700 ]
  [ "$(stat -c %a "$DIR/page-01.md")" = 600 ]
  [ "$(stat -c %a "$DA_HOME/state/pothole-runs/$RUN.json")" = 600 ]
}
