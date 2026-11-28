#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/floor.bats — #715: pull's deterministic floor (scripts/lib/floor.sh),
# its `steering`, `size` and `chars` (#923) checks on the candidate issue.md, driven directly:
# each test sources the libraries and sets TRUST_VAL by hand. The end-to-end
# legs through the real pull.sh are tests/floor-pull.bats.
# shellcheck disable=SC2154,SC2034  # $stderr is set by `run --separate-stderr`; TRUST_VAL is read by floor.sh
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'

setup() {
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/floor.sh"
  declare -gA TRUST_VAL=([allowed_steering]='[]' [size_cap]=65536)
  C="$BATS_TEST_TMPDIR/issue.md"
}

# _allow <entry>…: TRUST_VAL[allowed_steering] as the loader prints it.
_allow() {
  local e out="" sep=""
  for e in "$@"; do out+="$sep\"$e\""; sep=","; done
  TRUST_VAL[allowed_steering]="[$out]"
}

# _cand <body> [<labels csv>]: a candidate issue.md in the trust render's
# layout. The header is 9 lines (title … the header rule), so body line n is
# file line n + 9.
_cand() {
  printf '# acme/widgets#7 — Demo\n\n- State: open\n- Author: @alice\n- Labels: %s\n- URL: https://example.com/7\n- Created: 2026-11-20\n\n---\n\n%s\n\n---\n\n## Comments (0)\n' \
    "${2:-}" "$1" > "$C"
}

# _diag: stderr with each line's `<prog>: floor: ` prefix checked and removed.
_diag() {
  local line
  while IFS= read -r line; do
    [[ "$line" == *": floor: "* ]] || { echo "unprefixed line: $line" >&2; return 1; }
    printf '%s\n' "${line#*: floor: }"
  done <<<"$stderr"
}

REMEDY_LISTABLE="for the operator: remove the flag or label from the ticket, or list the entry in the trust policy's allowed_steering; a trusted approver then releases the quarantine"
REMEDY_UNLISTABLE="for the operator: remove the flag or label from the ticket (it cannot be listed in allowed_steering); a trusted approver then releases the quarantine"
REMEDY_SIZE="for the operator: shorten the ticket, or raise size_cap in the trust policy; a trusted approver then releases the quarantine"
REMEDY_LAST="for the operator: a release by a trusted approver holds until the title, the body or a trusted comment changes"

@test "floor: a benign candidate → no token, empty stderr, rc 0" {
  _cand $'Plain prose.\n\n## Workflow notes\ntier: not a flags block' 'bug, performance'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
}

@test "floor: steering — a disallowed value" {
  _cand $'Intro.\n\n## Workflow flags\ntier: oneshot'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = steering ]
  [ "$(_diag)" = "steering: '## Workflow flags' key 'tier' on body line 4 is not listed in allowed_steering
$REMEDY_LISTABLE
$REMEDY_LAST" ]
}

@test "floor: steering — an unknown key" {
  _cand $'## Workflow flags\nzz-unknown: 1'
  _allow 'tier: oneshot'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = steering ]
  [ "$(_diag)" = "steering: an unrecognised '## Workflow flags' key on body line 2 cannot be listed
$REMEDY_UNLISTABLE
$REMEDY_LAST" ]
}

@test "floor: steering — a disallowed duplicate below an allowed key" {
  _cand $'## Workflow flags\ntier: standard\ntier: oneshot'
  _allow 'tier: standard'
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
  [ "$(_diag)" = "steering: '## Workflow flags' key 'tier' on body line 3 is not listed in allowed_steering
$REMEDY_LISTABLE
$REMEDY_LAST" ]
}

@test "floor: steering — an empty value" {
  _cand $'## Workflow flags\nchecking-model:'
  _allow 'checking-model: fable'
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
  [ "$(_diag)" = "steering: '## Workflow flags' key 'checking-model' on body line 2 is not listed in allowed_steering
$REMEDY_UNLISTABLE
$REMEDY_LAST" ]
}

@test "floor: steering — a disallowed tier: label" {
  _cand 'Body.' 'bug, tier:check-haiku, tier:impl-opus'
  _allow 'tier:impl-opus'
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
  [ "$(_diag)" = "steering: 'tier:' label 1 of 2 is not listed in allowed_steering
$REMEDY_LISTABLE
$REMEDY_LAST" ]
}

@test "floor: steering — an unrecognised tier:* shape" {
  _cand 'Body.' 'tier:standard'
  _allow 'tier: standard'
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
  [ "$(_diag)" = "steering: 'tier:' label 1 of 1 is not listed in allowed_steering
$REMEDY_UNLISTABLE
$REMEDY_LAST" ]
}

@test "floor: listed entries pass and ordinary labels are ignored" {
  _cand $'## Workflow flags\ntier: standard\nchecking-model: fable\nresearch: required' 'bug, tier:impl-opus, help wanted'
  _allow 'tier: standard' 'checking-model: fable' 'research: required' 'tier:impl-opus'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
}

@test "floor: tier: oneshot quarantines unless the policy lists it" {
  _cand $'## Workflow flags\ntier: oneshot'
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
  _allow 'tier: oneshot'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "floor: a fenced flags block is not counted, nor a commented one" {
  _cand $'```\n## Workflow flags\ntier: oneshot\n```'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  _cand $'<!--\n## Workflow flags\ntier: oneshot\n-->'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  # positive control: the same block unfenced counts.
  _cand $'## Workflow flags\ntier: oneshot'
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
}

@test "floor: size — exactly size_cap passes, one more gives size, a 3-byte code point counts 3" {
  local n
  _cand 'Body.'
  n="$(wc -c < "$C")"
  TRUST_VAL[size_cap]="$n"
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  TRUST_VAL[size_cap]="$((n - 1))"
  run --separate-stderr floor_run "$C"
  [ "$output" = size ]
  [ "$(_diag)" = "size: $n bytes staged, size_cap is $((n - 1))
$REMEDY_SIZE
$REMEDY_LAST" ]
  # One code point of three bytes (U+20AC) over a cap of n + 2 is over.
  _cand $'Body.\xe2\x82\xac'
  [ "$(wc -c < "$C")" -eq "$((n + 3))" ]
  TRUST_VAL[size_cap]="$((n + 2))"
  run --separate-stderr floor_run "$C"
  [ "$output" = size ]
  TRUST_VAL[size_cap]=0
  run --separate-stderr floor_run "$C"
  [ "$output" = size ]
}

@test "floor: both fail → the token is steering and both diagnostics print" {
  _cand $'## Workflow flags\ntier: oneshot'
  TRUST_VAL[size_cap]=10
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = steering ]
  [ "$(_diag)" = "steering: '## Workflow flags' key 'tier' on body line 2 is not listed in allowed_steering
size: $(wc -c < "$C") bytes staged, size_cap is 10
$REMEDY_LISTABLE
$REMEDY_SIZE
$REMEDY_LAST" ]
}

@test "floor: a label shaped like a body entry quarantines" {
  local l
  _allow 'tier: oneshot' 'tier: opus-checking'
  for l in 'tier: oneshot' 'tier: opus-checking'; do
    _cand 'Body.' "$l"
    run --separate-stderr floor_run "$C"
    [ "$output" = steering ] || { echo "label '$l' passed" >&2; return 1; }
    [[ "$(_diag)" == *"$REMEDY_UNLISTABLE"* ]]
  done
}

@test "floor: each remedy line prints only for its class" {
  _cand 'Body.'
  TRUST_VAL[size_cap]=10
  run --separate-stderr floor_run "$C"
  [ "$output" = size ]
  [[ "$stderr" != *"allowed_steering"* ]]
  TRUST_VAL[size_cap]=65536
  _cand $'## Workflow flags\nzz-unknown: 1'
  run --separate-stderr floor_run "$C"
  [[ "$(_diag)" == *"$REMEDY_UNLISTABLE"* ]]
  [[ "$(_diag)" != *"$REMEDY_LISTABLE"* ]]
  [[ "$(_diag)" != *"$REMEDY_SIZE"* ]]
}

@test "floor: glob characters are not patterns" {
  local v
  _allow 'tier: oneshot'
  for v in 'one*' '?neshot' '[o]neshot'; do
    _cand $'## Workflow flags\ntier: '"$v"
    run --separate-stderr floor_run "$C"
    [ "$output" = steering ] || { echo "'tier: $v' passed" >&2; return 1; }
  done
  _allow 'tier:check-fable'
  _cand 'Body.' 'tier:check-*'
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
}

@test "floor: floor_steering_listed matches by equality, body entries against body entries and labels against labels" {
  _allow 'tier: oneshot' 'tier:check-fable' 'tier:impl-*' 'research: required'
  floor_steering_listed body 'tier: oneshot'
  floor_steering_listed body 'research: required'
  floor_steering_listed label 'tier:check-fable'
  # Shapes never cross: a label spelled as the body entry is not it, and back.
  run floor_steering_listed label 'tier: oneshot'
  [ "$status" -eq 1 ]
  run floor_steering_listed body 'tier:check-fable'
  [ "$status" -eq 1 ]
  # Equality only: `*` is a literal, never a pattern, on either side.
  floor_steering_listed label 'tier:impl-*'
  run floor_steering_listed label 'tier:impl-fable'
  [ "$status" -eq 1 ]
  run floor_steering_listed body 'tier: one*'
  [ "$status" -eq 1 ]
  run floor_steering_listed body 'tier: oneshot '
  [ "$status" -eq 1 ]
  run floor_steering_listed body ''
  [ "$status" -eq 1 ]
  # An empty policy lists nothing.
  _allow
  run floor_steering_listed body 'tier: oneshot'
  [ "$status" -eq 1 ]
  # The check consults it, so the check and pull's scaffold cannot part.
  _cand $'## Workflow flags\ntier: oneshot' 'tier:check-fable'
  # shellcheck disable=SC2317  # invoked by floor_run
  floor_steering_listed() { return 0; }
  run --separate-stderr floor_run "$C"
  [ "$output" = "" ]
  floor_steering_listed() { return 1; }
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
  [ "$(grep -c 'is not listed in allowed_steering' <<<"$stderr")" -eq 2 ]
}

@test "floor: cannot run → rc 3, no token" {
  run --separate-stderr floor_run "$BATS_TEST_TMPDIR/missing.md"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  _cand 'Body.'
  unset 'TRUST_VAL[size_cap]'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  TRUST_VAL[size_cap]='1e9'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 3 ]
  TRUST_VAL[size_cap]='12345678901'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 3 ]
}

@test "floor: a reader that fails is could-not-run, never an empty result" {
  # A hostile candidate: unlisted steering in the body and in a label. If a
  # failed reader read as "no rows", it would pass; it must be rc 3.
  _cand $'## Workflow flags\ntier: oneshot'
  flags_enumerate() { return 5; }
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 3 ] || { echo "enumerate fails: rc $status out '$output'" >&2; return 1; }
  [ "$output" = "" ]
  unset -f flags_enumerate
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/flags.sh"
  _cand 'Body.' 'tier:check-haiku'
  issue_labels() { return 4; }
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 3 ] || { echo "issue_labels fails: rc $status out '$output'" >&2; return 1; }
  [ "$output" = "" ]
}

@test "floor: a failing check wins over one that cannot run" {
  _cand $'## Workflow flags\ntier: oneshot'
  TRUST_VAL[size_cap]='bogus'
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = steering ]
}

# _forms: every stderr line is one of the fixed diagnostic forms.
_forms() {
  local line re
  re="^(steering: '## Workflow flags' key '(tier|research|spike|implementation-model|checking-model)' on body line [0-9]+ is not listed in allowed_steering"
  re+="|steering: an unrecognised '## Workflow flags' key on body line [0-9]+ cannot be listed"
  re+="|steering: 'tier:' label [0-9]+ of [0-9]+ is not listed in allowed_steering"
  re+="|size: [0-9]+ bytes staged, size_cap is [0-9]+"
  re+="|chars: (title|body|label|state|author|comment:[A-Za-z0-9_.-]{1,64}) line [1-9][0-9]* (U\\+[0-9A-F]{4,6}|0x[0-9A-F]{2})"
  re+="|(steering|size|chars): [0-9]+ more not shown"
  re+="|(steering|size): waived: released by a trusted approver and unchanged since \\(human PASS\\)"
  re+="|for the operator: .*)$"
  local diag
  diag="$(_diag)" || return 1   # an unprefixed line (a tool's own) fails here
  while IFS= read -r line; do
    [[ "$line" =~ $re ]] || { echo "unexpected line: $line" >&2; return 1; }
  done <<<"$diag"
}

@test "floor: diagnostics carry no ticket byte" {
  _cand $'## Workflow flags\nSENTINEL-key: x\ntier: SENTINEL-value\nchecking-model: opus SENTINEL' 'tier:check-SENTINEL, tier:SENTINEL, SENTINEL-plain'
  TRUST_VAL[size_cap]=10
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
  [[ "$stderr" != *SENTINEL* ]]
  _forms
}

@test "floor: diagnostics carry no ticket byte — invalid UTF-8 and a NUL, under each awk" {
  local impl shim="$BATS_TEST_TMPDIR/awkshim"
  printf '# acme/widgets#7 — Demo\n\n- State: open\n- Author: @alice\n- Labels: tier:\xff\x00SENTINEL\n- URL: u\n- Created: \n\n---\n\n## Workflow flags\ntier: one\x00shot SENTINEL\xfe\nzz\xff-key: SENTINEL\nresearch: \x00SENTINEL\xc3\x28\n\n---\n\n## Comments (0)\n' > "$C"
  mkdir -p "$shim"
  for impl in awk "LC_ALL=C awk" mawk; do
    if [ "$impl" = mawk ]; then
      command -v mawk >/dev/null || continue
      printf '#!/usr/bin/env bash\nexec mawk "$@"\n' > "$shim/awk"
      chmod +x "$shim/awk"
      PATH="$shim:$PATH" run --separate-stderr floor_run "$C"
    elif [ "$impl" = "LC_ALL=C awk" ]; then
      LC_ALL=C run --separate-stderr floor_run "$C"
    else
      run --separate-stderr floor_run "$C"
    fi
    [ "$status" -eq 0 ] || { echo "$impl: rc $status" >&2; return 1; }
    [ "$output" = steering ] || { echo "$impl: token '$output'" >&2; return 1; }
    [[ "$stderr" != *SENTINEL* ]] || { echo "$impl: sentinel on stderr" >&2; return 1; }
    _forms || { echo "$impl: a tool-printed line" >&2; return 1; }
  done
}

@test "floor: a NUL beside a TAB in a value is read as the scaffold reads it (review I1)" {
  # bash drops the NUL on both sides; the floor must then keep the TAB that
  # flags_get keeps, so a value the scaffold would refuse is never listed.
  _allow 'tier: oneshot' 'checking-model: fable'
  local v
  for v in 'tier:\x00\toneshot' 'tier: oneshot\t\x00' 'checking-model:\x00\tfable'; do
    printf '# acme/widgets#7 — Demo\n\n- State: open\n- Author: @alice\n- Labels: \n- URL: u\n- Created: \n\n---\n\n## Workflow flags\n%b\n\n---\n\n## Comments (0)\n' "$v" > "$C"
    run --separate-stderr floor_run "$C"
    [ "$status" -eq 0 ] || { echo "$v: rc $status" >&2; return 1; }
    [ "$output" = steering ] || { echo "$v: token '$output'" >&2; return 1; }
    [[ "$(_diag)" == *"$REMEDY_UNLISTABLE"* ]] || { echo "$v: no unlistable remedy" >&2; return 1; }
  done
}

@test "floor: a value ending in an incomplete UTF-8 lead byte is still read (red team)" {
  # Under a UTF-8 locale, bash's read takes the LF after a lone lead byte as data:
  # the last row was dropped (no token) and a middle row merged with the next.
  locale -a 2>/dev/null | grep -qix 'c.utf-\?8' || skip "no C.UTF-8 locale"
  local v
  for v in 'tier: oneshot\xe3' 'tier: oneshot\xc2' 'zz: 1\xe3'; do
    printf '# acme/widgets#7 — Demo\n\n- State: open\n- Author: @alice\n- Labels: \n- URL: u\n- Created: \n\n---\n\n## Workflow flags\n%b\n\n---\n\n## Comments (0)\n' "$v" > "$C"
    LC_ALL=C.UTF-8 run --separate-stderr floor_run "$C"
    [ "$status" -eq 0 ] || { echo "$v: rc $status" >&2; return 1; }
    [ "$output" = steering ] || { echo "$v: token '$output'" >&2; return 1; }
  done
  # A middle row: both rows are checked, each on its own line.
  printf '# acme/widgets#7 — Demo\n\n- State: open\n- Author: @alice\n- Labels: \n- URL: u\n- Created: \n\n---\n\n## Workflow flags\ntier: oneshot\xe3\nresearch: maybe\n\n---\n\n## Comments (0)\n' > "$C"
  LC_ALL=C.UTF-8 run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
  [ "$(_diag | grep -c '^steering: ')" -eq 2 ]
  [[ "$(_diag)" == *"key 'research' on body line 3 is not listed"* ]]
}

@test "floor: each check prints at most FLOOR_SAY_MAX diagnostics, then a count (red team)" {
  local body='## Workflow flags' i
  for i in $(seq 1 50); do body+=$'\n''zz: 1'; done
  _cand "$body"
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = steering ]
  [ "$(_diag | grep -c "^steering: an unrecognised")" -eq "$FLOOR_SAY_MAX" ]
  [ "$(_diag | grep -c '^steering: 30 more not shown$')" -eq 1 ]
  # The remedy lines are never capped and still come last.
  [ "$(_diag | tail -n 2)" = "$REMEDY_UNLISTABLE
$REMEDY_LAST" ]
  _forms
}

# ---- #923: the `chars` check ---------------------------------------------------

REMEDY_CHARS="for the operator: edit the text, remove the label that holds the character, or add the character to the trust policy's allowed_chars (a run longer than two, or invalid UTF-8, can only be edited out); a trusted approver then releases the quarantine"
REMEDY_CHARS_LAST="for the operator: a chars quarantine released without one of these fixes quarantines again on every pull"

# _pt <printf-format>: the bytes, for _cand's arguments.
# shellcheck disable=SC2059  # the test's own formats
_pt() { printf "$1"; }

@test "floor: chars — each AC code point quarantines; U+E000 passes" {
  local pair cp bytes
  for pair in '202E:\xe2\x80\xae' 'E0041:\xf3\xa0\x81\x81' '200B:\xe2\x80\x8b' 'FE00:\xef\xb8\x80' \
              '00AD:\xc2\xad' '0007:\x07' '0378:\xcd\xb8'; do
    cp="${pair%%:*}" bytes="${pair#*:}"
    _cand "$(_pt "a${bytes}b")"
    run --separate-stderr floor_run "$C"
    [ "$status" -eq 0 ] || { echo "U+$cp: rc $status" >&2; return 1; }
    [ "$output" = "chars
detail: body line 1 U+$cp" ] || { echo "U+$cp: stdout '$output'" >&2; return 1; }
    [ "$(_diag)" = "chars: body line 1 U+$cp
$REMEDY_CHARS
$REMEDY_CHARS_LAST" ] || { echo "U+$cp: stderr '$stderr'" >&2; return 1; }
  done
  _cand "$(_pt 'a\xee\x80\x80b')"
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
}

@test "floor: chars — invalid UTF-8 and an encoded lone surrogate" {
  _cand "$(_pt 'ok\nab\xffcd')"
  run --separate-stderr floor_run "$C"
  [ "$output" = "chars
detail: body line 2 0xFF" ]
  _cand "$(_pt 'x\xed\xa0\x80y')"
  run --separate-stderr floor_run "$C"
  [ "$output" = "chars
detail: body line 1 0xED" ]
}

@test "floor: chars — a label, and a JIRA-shaped Author value" {
  _cand 'Body.' "$(_pt 'bug, x\xe2\x80\xaey')"
  run --separate-stderr floor_run "$C"
  [ "$output" = "chars
detail: label line 1 U+202E" ]
  printf '# acme/widgets#7 \xe2\x80\x94 Demo\n\n- State: open\n- Author: @Ann \xe2\x80\xae Lee\n- Labels: \n- URL: u\n- Created: \n\n---\n\nBody.\n\n---\n\n## Comments (0)\n' > "$C"
  run --separate-stderr floor_run "$C"
  [ "$output" = "chars
detail: author line 1 U+202E" ]
}

@test "floor: chars — line 3, and a second hit" {
  _cand "$(_pt 'a\nb\nc\xe2\x80\xae')"
  run --separate-stderr floor_run "$C"
  [ "$output" = "chars
detail: body line 3 U+202E" ]
  _cand "$(_pt 'a\nb\nc\xe2\x80\xae\nd\xe2\x80\x8b')"
  run --separate-stderr floor_run "$C"
  [ "$output" = "chars
detail: body line 3 U+202E (+1 more)" ]
  [ "$(_diag | head -n 2)" = "chars: body line 3 U+202E
chars: body line 4 U+200B" ]
}

@test "floor: chars — steering wins the token and chars still speaks" {
  _cand "$(_pt '## Workflow flags\ntier: oneshot\n\nx\xe2\x80\xae')"
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = steering ]
  [ "$(_diag)" = "steering: '## Workflow flags' key 'tier' on body line 2 is not listed in allowed_steering
chars: body line 4 U+202E
$REMEDY_LISTABLE
$REMEDY_LAST
$REMEDY_CHARS
$REMEDY_CHARS_LAST" ]
}

@test "floor: chars — at most FLOOR_SAY_MAX diagnostics, then a count" {
  local body="" i
  for i in $(seq 1 50); do body+="$(_pt 'x\xe2\x80\xae')"$'\n'; done
  _cand "$body"
  run --separate-stderr floor_run "$C"
  [ "$output" = "chars
detail: body line 1 U+202E (+49 more)" ]
  [ "$(_diag | grep -c '^chars: body line ')" -eq "$FLOOR_SAY_MAX" ]
  [ "$(_diag | grep -c '^chars: 30 more not shown$')" -eq 1 ]
  [ "$(_diag | tail -n 2)" = "$REMEDY_CHARS
$REMEDY_CHARS_LAST" ]
  _forms
}

@test "floor: chars — could not run is rc 3" {
  local lib="$BATS_TEST_TMPDIR/lib" stub
  cp -R "$PLUGIN_ROOT/scripts/lib" "$lib"
  for stub in 'exit 3' 'exit 1' 'printf "hits 2\nbody line 1 U+202E\n"' 'printf "hits 1\nbody line 1 U+202E SENTINEL\n"' \
              'printf "hits 0\nbody line 1 U+202E\n"' 'printf "junk\n"' 'printf "hits 1\nbody line 0 U+202E\n"'; do
    printf '#!/usr/bin/env python3\nimport subprocess, sys\nsys.exit(subprocess.call(["bash", "-c", %s]))\n' "'$stub'" > "$lib/chars.py"
    # shellcheck source=/dev/null
    source "$lib/floor.sh"
    _cand 'Body.'
    run --separate-stderr floor_run "$C"
    [ "$status" -eq 3 ] || { echo "stub '$stub': rc $status" >&2; return 1; }
    [ "$output" = "" ] || { echo "stub '$stub': token '$output'" >&2; return 1; }
  done
}

@test "floor: chars — an unset or empty QUARANTINE_DETAIL_RE is rc 3" {
  _cand "$(_pt 'a\xe2\x80\xaeb')"
  QUARANTINE_DETAIL_RE=''
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  unset QUARANTINE_DETAIL_RE
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
}

@test "floor: chars — diagnostics carry no ticket byte" {
  printf '# acme/widgets#7 \xe2\x80\x94 SENTINEL\xe2\x80\xaeSENTINEL\n\n- State: open\n- Author: @SENTINEL\xe2\x80\xae\n- Labels: SENTINEL\xe2\x80\xae\n- URL: u\n- Created: \n\n---\n\nSENTINEL\xe2\x80\xaeSENTINEL\xff\n\n---\n\n## Comments (0)\n' > "$C"
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "chars
detail: title line 1 U+202E (+3 more)" ]
  [[ "$output$stderr" != *SENTINEL* ]]
  _forms
}

# _staged <body-json> <total|null> [<trusted-comment-json>…]: staging_render.py
# on a fixed header, that body and that trusted set, into $C with its sidecars.
_staged() {
  local body="$1" total="$2" d="$BATS_TEST_TMPDIR"
  shift 2
  printf '{"title":"Demo","body":%s,"state":"open","author":"@alice","labels":[],"url":"u","createdAt":"2026-11-20"}' \
    "$body" > "$d/fields.json"
  jq -nc --argjson t "$total" '{total: $t, granted: [], trusted: [$ARGS.positional[] | fromjson], meta: []}' \
    --args "$@" > "$d/comments.json"
  python3 -I -X utf8 "$PLUGIN_ROOT/scripts/lib/staging_render.py" "$d/fields.json" "$d/comments.json" "$C" \
    acme/widgets 7 "github:github.com/acme/widgets#7" > /dev/null
}

@test "floor: chars uses the spans sidecar when floor_run is given one" {
  # A hit after the body's own full trailer, and one in a trusted comment.
  _staged '"one\n\n---\n\n## Comments (0)\n\ntail\u202e"' 1 \
    '{"id":"c1","author":"bob","created":"2026-11-20T10:00:00Z","body":"x\u202e"}'
  run --separate-stderr floor_run "$C" "$C.spans.json"
  [ "$status" -eq 0 ]
  [ "$output" = "chars
detail: body line 7 U+202E (+1 more)" ]
  [ "$(_diag)" = "chars: body line 7 U+202E
chars: comment:c1 line 1 U+202E
$REMEDY_CHARS
$REMEDY_CHARS_LAST" ]
  # Without the sidecar the layout parse cuts the body at its own trailer and
  # never reads the comment: the hits are missed (why pull passes the spans).
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  # A sidecar that is named but missing or malformed could not run.
  run --separate-stderr floor_run "$C" "$BATS_TEST_TMPDIR/missing.json"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  printf '[["body",0,1]]\n' > "$BATS_TEST_TMPDIR/bad.json"
  run --separate-stderr floor_run "$C" "$BATS_TEST_TMPDIR/bad.json"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  # A failed post-fetch read (`## Comments (?)`): the layout cannot read it,
  # the spans can.
  _staged '"Body."' null
  run --separate-stderr floor_run "$C" "$C.spans.json"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
}

# ---- #953: the human PASS ------------------------------------------------------

WAIVED="waived: released by a trusted approver and unchanged since (human PASS)"

@test "floor: under the human PASS a steering failure and a size failure print the waived line and no token" {
  _cand $'## Workflow flags\ntier: oneshot\nzz-unknown: 1' 'tier:check-haiku'
  TRUST_VAL[size_cap]=10
  # Without the PASS both fail: steering wins the token, every class speaks.
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
  [[ "$stderr" == *"$REMEDY_SIZE"* ]]
  QUARANTINE_HUMAN_PASS=1
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$(_diag)" = "steering: $WAIVED
size: $WAIVED" ]
  _forms
  # The waived checks leave their remedy classes clear.
  floor_run "$C" 2>/dev/null
  [ "$_FLOOR_CLASS_LISTABLE$_FLOOR_CLASS_UNLISTABLE$_FLOOR_CLASS_SIZE$_FLOOR_CLASS_CHARS" = 0000 ]
  # A check that passes says nothing under the PASS either.
  _cand 'Plain prose.'
  TRUST_VAL[size_cap]=65536
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
  # Only the exact value 1 is the PASS.
  _cand $'## Workflow flags\ntier: oneshot'
  QUARANTINE_HUMAN_PASS=yes
  run --separate-stderr floor_run "$C"
  [ "$output" = steering ]
}

@test "floor: under the human PASS chars still quarantines, with no steering remedy line" {
  _cand "$(_pt '## Workflow flags\ntier: oneshot\n\nx\xe2\x80\xae')"
  QUARANTINE_HUMAN_PASS=1
  run --separate-stderr floor_run "$C"
  [ "$status" -eq 0 ]
  [ "$output" = "chars
detail: body line 4 U+202E" ]
  [ "$(_diag)" = "steering: $WAIVED
chars: body line 4 U+202E
$REMEDY_CHARS
$REMEDY_CHARS_LAST" ]
  _forms
  floor_run "$C" >/dev/null 2>&1
  [ "$_FLOOR_CLASS_LISTABLE$_FLOOR_CLASS_UNLISTABLE$_FLOOR_CLASS_SIZE$_FLOOR_CLASS_CHARS" = 0001 ]
}
