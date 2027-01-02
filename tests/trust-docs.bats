#!/usr/bin/env bats
# #713 task 9: the trust policy's documentation stays equal to the code — the
# spec §3.8 key table to trust_policy.py's KEYS (one claim, two homes), and
# the pointers that lead an operator to §3.8.

load 'lib/bats-helpers'
load 'lib/trust-fixture'
. "$(dirname "$BATS_TEST_FILENAME")/lib/changelog-text.bash"

SPEC="$PLUGIN_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md"

# _key_rows: stdin markdown → `key|type`, one per row of the table headed
# `| Key | Type | Default |`. The one parser for the spec side.
_key_rows() {
  awk -F'|' '
    /^\| *Key *\| *Type *\| *Default *\|/ { on = 1; next }
    on && /^\|[- |]+\|$/ { next }
    on && /^\|/ { k = $2; t = $3; gsub(/^ +| +$|`/, "", k); gsub(/^ +| +$|`/, "", t); print k "|" t; next }
    on { exit }'
}

@test "docs: spec key table equals KEYS" {
  local spec code
  spec="$(_key_rows < "$SPEC" | sort)"
  code="$(trust_py keys | tr '\t' '|' | sort)"
  [ "$(grep -c . <<<"$code")" -ge 30 ]
  [ "$spec" = "$code" ] || { diff <(echo "$spec") <(echo "$code"); false; }
}

# _default_cell <key>: the Default cell of <key>'s row in the spec key table,
# as written (backticks kept); nothing when the table has no such row.
_default_cell() {
  awk -F'|' -v want="$1" '
    /^\| *Key *\| *Type *\| *Default *\|/ { on = 1; next }
    on && /^\|[- |]+\|$/ { next }
    on && /^\|/ { k = $2; d = $4; gsub(/^ +| +$|`/, "", k); gsub(/^ +| +$/, "", d); if (k == want) print d; next }
    on { exit }' "$SPEC"
}

@test "docs: §3.8 states the approval and provenance defaults" {
  local pol="$BATS_TEST_TMPDIR/p" row key want sec
  # positive control: the parser reads a row that was there before #716.
  [ "$(_default_cell size_cap)" = '`65536`' ]
  # approval has no default: every policy sets it.
  [ "$(_default_cell approval)" = required ] || { echo "approval: $(_default_cell approval)" >&2; return 1; }
  # The other three cells are the loader's defaults, as `get` prints them.
  trust_fixture_policy "$pol"
  for row in 'provenance|"required"' 'approver_not_author|true' 'require_trusted_reporter|false'; do
    key="${row%%|*}" want="${row#*|}"
    [ "$(_default_cell "$key")" = "\`$want\`" ] || { echo "$key: $(_default_cell "$key")" >&2; return 1; }
    run trust_py get "$pol" "$key"
    [ "$status" -eq 0 ]
    [ "$output" = "$want" ]
  done
  # The prose names the shape the loader's two approval messages print.
  sec="$(awk '/^### 3.8 Trust policy/ { on = 1 } /^## 4\./ { on = 0 } on' "$SPEC")"
  [[ "$sec" == *'{kind = "label"|"status", id = "<tracker id>"}'* ]]
  grep -qF "APPROVAL_SHAPE = '{kind = \"label\"|\"status\", id = \"<tracker id>\"}'" \
    "$PLUGIN_ROOT/scripts/lib/trust_policy.py"
}

@test "docs: §3.8 and §8 cover the trust policy" {
  grep -q '^### 3.8 Trust policy' "$SPEC"
  grep -q '^### 8.2 Gates under trust' "$SPEC"
  local sec
  sec="$(awk '/^### 3.8 Trust policy/ { on = 1 } /^## 4\./ { on = 0 } on' "$SPEC")"
  local want
  for want in /etc/devagent/trust /c/ProgramData/devagent/trust '$HOME/.config/devagent/trust' \
              'exit 9' 'exit 10' digest single_identity system_policy '#902' '#720' 'gh auth status'; do
    [[ "$sec" == *"$want"* ]] || { echo "§3.8 lacks: $want" >&2; return 1; }
  done
}

@test "docs: README, the config skel, doctor.md and CHANGELOG point at §3.8" {
  grep -q '§3.8' "$PLUGIN_ROOT/README.md"
  grep -q '§3.8' "$PLUGIN_ROOT/templates/config.toml.skel"
  grep -q '§3.8' "$PLUGIN_ROOT/commands/doctor.md"
  # From [Unreleased] to the end, so a release cut that moves the entry under
  # a dated heading keeps this green.
  awk '/^## \[Unreleased\]/ { on = 1; next } on' "$PLUGIN_ROOT/CHANGELOG.md" | grep -q '#713'
}

@test "docs: the hermetic guard's system locations equal TRUST_SYSTEM_DIRS" {
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/trust.sh"
  local guard
  guard="$(sed -n 's/^for _trust_loc in \(.*\); do$/\1/p' "$PLUGIN_ROOT/tests/lib/hermetic-env.bash" \
    | tr ' ' '\n' | grep -v HOME)"
  # positive control: the parser found the guard's loop.
  [ -n "$guard" ]
  [ "$guard" = "$(printf '%s\n' "${TRUST_SYSTEM_DIRS[@]}")" ] \
    || { echo "hermetic guard: $guard; TRUST_SYSTEM_DIRS: ${TRUST_SYSTEM_DIRS[*]}" >&2; false; }
}

# --- #715: staging, the trust render and the floor

@test "docs: §3.3 names state/staging and §9.3 carries the trust render (#715)" {
  local s33 s93
  s33="$(awk '/^### 3\.3 / { on = 1 } /^### 3\.4 / { on = 0 } on' "$SPEC")"
  s93="$(awk '/^### 9\.3 / { on = 1 } /^### 9\.3\.1 / { on = 0 } on' "$SPEC")"
  [[ "$s33" == *"state/staging"* ]]
  [[ "$s33" == *"trap staging_discard EXIT"* ]]
  [[ "$s93" == *"<U+00HH>"* ]]
  [[ "$s93" == *"With no trust policy in scope, \`pull.sh\` writes this verbatim"* ]]
}

@test "docs: pull.md covers the floor (#715)" {
  local sec want
  sec="$(awk '/^## Under a trust policy/ { on = 1; next } /^## / { on = 0 } on' "$PLUGIN_ROOT/commands/pull.md")"
  for want in allowed_steering size_cap '`steering`' '`size`' 'state/staging'; do
    [[ "$sec" == *"$want"* ]] || { echo "pull.md's trust section lacks: $want" >&2; return 1; }
  done
}

@test "docs: the sample policies load (#715)" {
  local sample six e list
  # The toml sample in pull.md's trust section.
  sample="$(awk '/^## Under a trust policy/ { on = 1 } on && /^```toml/ { f = 1; next } f && /^```/ { exit } f' "$PLUGIN_ROOT/commands/pull.md")"
  [[ "$sample" == *allowed_steering* ]]
  # #716: the sample carries its own approval, so it loads without the
  # fixture's default; it is github-only, so it lists no revoking status.
  grep -qxF 'approval = { kind = "label", id = "LA_kwDOexample" }' <<<"$sample"
  [ "$(grep -c revoking <<<"$sample")" -eq 0 ]
  grep -qxF 'provenance = "required"' <<<"$sample"
  grep -qxF 'approver_not_author = true' <<<"$sample"
  trust_fixture_policy "$BATS_TEST_TMPDIR/a" "${TRUST_FIXTURE_MIN[@]}" "$sample"
  [ "$(grep -c '^approval' "$BATS_TEST_TMPDIR/a/policy.toml")" -eq 1 ]
  # #719: and its own claim label, without which every pull refuses.
  grep -qxF 'claim = "devagent:claimed"' <<<"$sample"
  [ "$(grep -c '^claim' "$BATS_TEST_TMPDIR/a/policy.toml")" -eq 1 ]
  run trust_py load "$BATS_TEST_TMPDIR/a"
  [ "$status" -eq 0 ] || { echo "pull.md sample: $output" >&2; return 1; }
  # The six entries the changelog says this queue uses.
  local cl; cl="$(changelog_text "$PLUGIN_ROOT")"
  six="$(sed -n '/this queue uses six entries/,/tier:impl-sonnet/p' <<<"$cl" | tr '\n' ' ' \
    | sed 's/.*this queue uses six entries,//; s/tier:impl-sonnet`.*/tier:impl-sonnet`/' | grep -oE '`[^`]+`' | tr -d '`')"
  [ "$(grep -c . <<<"$six")" -eq 6 ]
  list=""
  while IFS= read -r e; do list+="${list:+, }\"$e\""; done <<<"$six"
  trust_fixture_policy "$BATS_TEST_TMPDIR/b" "${TRUST_FIXTURE_MIN[@]}" "allowed_steering = [$list]"
  run trust_py load "$BATS_TEST_TMPDIR/b"
  [ "$status" -eq 0 ] || { echo "changelog six: $output" >&2; return 1; }
}

@test "docs: pull.md gives a consumer action for exit 1 under trust (#715)" {
  grep -Eq '^- `1` under a trust policy, with nothing written' "$PLUGIN_ROOT/commands/pull.md"
  grep -q 'do not retry in a loop' "$PLUGIN_ROOT/commands/pull.md"
}

# --- #923: the chars check

@test "docs: pull.md, §9.3 and §3.3 cover chars (#923)" {
  local sec s33 s93 want
  sec="$(awk '/^## Under a trust policy/ { on = 1; next } /^## / { on = 0 } on' "$PLUGIN_ROOT/commands/pull.md")"
  for want in '`chars`' allowed_chars '<U+XXXX>' 'detail:' 'remove the label' 'edit the text' 'subdivision-flag emoji'; do
    [[ "$sec" == *"$want"* ]] || { echo "pull.md's trust section lacks: $want" >&2; return 1; }
  done
  s33="$(awk '/^### 3\.3 / { on = 1 } /^### 3\.4 / { on = 0 } on' "$SPEC")"
  s93="$(awk '/^### 9\.3 / { on = 1 } /^### 9\.3\.1 / { on = 0 } on' "$SPEC")"
  [[ "$s33" == *".mixed.json"* ]]
  for want in '`chars`' '.mixed.json' 'Unicode 16.0.0'; do
    [[ "$s93" == *"$want"* ]] || { echo "spec 9.3 lacks: $want" >&2; return 1; }
  done
}

@test "docs: the changelog names the pinned Unicode version (#923)" {
  local v
  v="$(python3 -I -c 'import importlib.util, sys
s = importlib.util.spec_from_file_location("t", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.UNICODE_VERSION)' "$PLUGIN_ROOT/scripts/lib/chars_table.py")"
  [ "$v" = 16.0.0 ]
  [[ "$(changelog_text "$PLUGIN_ROOT")" == *"Unicode $v"* ]]
}

# --- #953: issue-fields, trusted comments, the hash and the human PASS

PULL_MD="$PLUGIN_ROOT/commands/pull.md"

# _spec_sec <start-re> <stop-re>: the spec's lines from <start-re> up to, not
# including, <stop-re>.
# The patterns go through the environment: `awk -v` would read their
# backslashes as escapes.
_spec_sec() {
  _SA="$1" _SB="$2" awk '$0 ~ ENVIRON["_SA"] { on = 1 } on && $0 ~ ENVIRON["_SB"] && !($0 ~ ENVIRON["_SA"]) { exit } on' "$SPEC"
}

# _has <name> <text> <want>…: every <want> is a substring of <text>.
_has() {
  local name="$1" text="$2" want
  shift 2
  for want in "$@"; do
    [[ "$text" == *"$want"* ]] || { echo "$name lacks: $want" >&2; return 1; }
  done
}

# _flat: stdin with every run of spaces and newlines made one space, so a
# pinned phrase does not depend on where the prose wraps.
_flat() { tr -s ' \n' '  '; }

# _lacks <name> <text> <unwanted>…: no <unwanted> is a substring of <text>.
_lacks() {
  local name="$1" text="$2" bad
  shift 2
  for bad in "$@"; do
    [[ "$text" != *"$bad"* ]] || { echo "$name still holds: $bad" >&2; return 1; }
  done
}

@test "docs: §9.1 lists issue-fields as MAY with its exit codes" {
  local s91 readme conf
  s91="$(_spec_sec '^### 9\.1 ' '^### 9\.2 ')"
  grep -Eq '^issue-fields +<repo> <num> +→ .*\(MAY\)$' <<<"$s91"
  _has "spec §9.1" "$s91" '`issue-fields`' 'read-only' 'title,state,author,labels,url,body,createdAt' \
    '`open`' '`@alice`' '`YYYY-MM-DD`' 'Extra keys are ignored' \
    '| 0 | one JSON object' '| 1 | a failed read' '| 2, 78 | unsupported' \
    '`fields-unsupported`' 'exit 9' '#900' \
    '`events`, `comment-records`, `whoami` and `issue-fields` exit 78.'
  # The seven required keys, each named.
  local k
  for k in title body state author labels url createdAt; do
    [[ "$s91" == *"\`$k\`"* ]] || { echo "spec §9.1 lacks key: $k" >&2; return 1; }
  done
  # The verb tables of README and docs/configuration.md list it too.
  readme="$(cat "$PLUGIN_ROOT/README.md")"
  conf="$(cat "$PLUGIN_ROOT/docs/configuration.md")"
  grep -Eq '^\| `issue-fields` +\| `<repo> <num>` +\|' <<<"$readme"
  grep -Eq '^\| `issue-fields` \| `<repo> <num>` \|' <<<"$conf"
  _has README "$readme" '`comment-records`, `whoami` and `issue-fields`'
  _has docs/configuration.md "$conf" '`comment-records`, `whoami` and `issue-fields`'
}

@test "docs: requirements FR-1, FR-99, FR-101 and FR-102 state #953's trusted comments, release and baseline (#953 redmr)" {
  local req
  req="$(tr '\n' ' ' < "$PLUGIN_ROOT/docs/requirements.md" | tr -s ' ')"
  _has requirements.md "$req" 'only the trusted comments, and the rest as their count: FR-102' \
    'waives the size and steering checks, never the character check' \
    'unchanged since it' 'the title, the body and trusted comments, and no session' \
    'opens a revision of the plan, or marks the issue stuck'
  _lacks requirements.md "$req" 'the comments only as their count' '(planned) trusted comments'
}

@test "docs: §9.3 carries the composed layout and the count line" {
  local s93
  s93="$(_spec_sec '^### 9\.3 ' '^### 9\.3\.1 ')"
  _has "spec §9.3" "$s93" 'issue-fields' 'comment-records' \
    '### @<author id> · <created date> · comment <id>' \
    '<k> comments not rendered (untrusted, edited, widening or signature)' \
    'comments not rendered (the events or comment-records read failed)' \
    '## Comments (<n, or ? after a failed read>)' \
    '.spans.json' 'rendered whole' '`flags_get`'
  _lacks "spec §9.3" "$s93" 'Comments not rendered under trust' 'until #953' 'Accepted residual (until'
  _lacks "spec" "$(cat "$SPEC")" 'Comments not rendered under trust' 'until #953'
}

@test "docs: §8.2 carries the hash domain, the escaping, both recognizers, the per-backend table and the residuals" {
  local s82 kat want_sha line
  s82="$(_spec_sec '^### 8\.2 ' '^## 9\. ')"
  # The hash domain and its encoding.
  _has "spec §8.2" "$s82" 'sow.py' '`key`' '`title`' '`body`' '`comments`' \
    'ordered by id compared as strings' 'RFC 8785' '`\u00xx`' 'U+007F' \
    'no insignificant whitespace' '"comments":[]'
  # Normalization, applied once.
  _has "spec §8.2" "$s82" 'once, to raw text' 'not idempotent' 'one leading BOM' \
    'CRLF' 'trailing U+0020 and U+0009' 'trailing LFs'
  # Both recognizers, keyed on the first line that is empty after normalization.
  _has "spec §8.2" "$s82" '`devagent-scope:`' '`devagent-sig v1`' '`devagent-release v1`' \
    '`{noformat}`' 'empty after normalization' 'U+000B, U+000C or U+00A0'
  # The trusted set, the fold and its per-backend table.
  _has "spec §8.2" "$s82" '`trusted_approvers`' '`edited-comment`' \
    '| change at or after the anchor | evidence | GitHub | GitLab, JIRA |' \
    'no deletion kind: residual' 'same-second'
  # Both residuals of the issue, the fold's own, and the render's (#953 redmr).
  _has "spec §8.2" "$s82" 'self-deletion' 'unmeasured' 'GitLab and JIRA' \
    'widening or signature form' 'the hash still catches' \
    'The body can imitate a trusted comment' 'prints and logs a fixed-words note after PASS'
  # Rule 0 with no baseline: the scaffolding pull writes H'.
  _has "spec §8.2" "$s82" "the pull that scaffolded the checklist writes H'"
  # The statement of work holds trusted comments, and the domain follows the
  # policy (wherever the prose wraps).
  _has "spec §8.2" "$(_flat <<<"$s82")" 'comment before approving' 'voids that release' \
    'Adding or removing an approver'
  # Unsticking clears the STUCK for good only when the anchor row itself was
  # the stuck row (it then matches rule 4); otherwise the next pull re-marks it.
  local f82
  f82="$(_flat <<<"$s82")"
  _has "spec §8.2" "$f82" \
    'marks the issue STUCK again unless the anchor row now matches rule 4' \
    'when the stuck row was the anchor row itself' '`--pending`'
  _lacks "spec §8.2" "$f82" 'alone changes only the current step, so the next pull marks the issue STUCK again.'
  # The fold's deletion row tests the deleted comment's author.
  _has "spec §8.2" "$f82" 'every deletion counts whose deleted author passes the predicate, is `?`'
  # The human PASS and the baseline rules.
  _has "spec §8.2" "$s82" 'human PASS' '`steering` and `size`' '`screen`' '`chars`' '`provenance`' \
    'sow_hash' 'statement of work changed since the plan (sow_hash <old> -> <new>)' \
    '--no-chain' 'stuck.sh' 'exit 10'
  _has "spec §8.2" "$s82" '`SOW_PASS_WHY`' 'trust: a release by a trusted approver is not honoured: <reason>'
  # The known answer, equal to tests/test_sow.py's and to its own bytes.
  want_sha="$(sed -n 's/^KAT_SHA = "\([0-9a-f]\{64\}\)"$/\1/p' "$PLUGIN_ROOT/tests/test_sow.py")"
  [ "${#want_sha}" -eq 64 ]
  _has "spec §8.2" "$s82" "$want_sha" '304 bytes'
  kat="$(awk '/^\*\*The known answer\.\*\*/ { k = 1 } k && /^```json$/ { f = 1; next } f { print; exit }' <<<"$s82")"
  [ -n "$kat" ]
  [ "$(printf '%s' "$kat" | LC_ALL=C wc -c | tr -d ' ')" -eq 304 ]
  line="$(printf '%s' "$kat" | sha256sum)"
  [ "${line%% *}" = "$want_sha" ]
}

@test "docs: §3.5 lists sow_hash and the read-failed skip" {
  local s35 s31 s33
  s35="$(_spec_sec '^### 3\.5 ' '^### 3\.6 ')"
  grep -Eq '^├── sow_hash +# #953' <<<"$s35"
  _has "spec §3.5" "$s35" '64 lowercase hex' 'post-fetch read failed' \
    'park, resume, displacement and re-pull leave it alone' 'delete it'
  s31="$(_spec_sec '^### 3\.1 ' '^### 3\.2 ')"
  _has "spec §3.1" "$s31" 'sow.py — #953' 'sow.sh — #953' 'staging_render.py'
  s33="$(_spec_sec '^### 3\.3 ' '^### 3\.4 ')"
  _has "spec §3.3" "$s33" 'fields.json' 'events.tsv' 'crecs.jsonl' 'comments.json' 'issue.md.spans.json'
}

@test "docs: pull.md covers the human PASS, the in-work release, clearing its STUCK, the read-failed skip, the unlisted-steering lines and the 0-comments log line" {
  local sec all
  sec="$(awk '/^## Under a trust policy/ { on = 1; next } /^## / { on = 0 } on' "$PULL_MD")"
  all="$(cat "$PULL_MD")"
  # Trusted comments and the render's count lines.
  _has "pull.md trust section" "$sec" 'trusted comment' '`issue-fields`' '`comment-records`' \
    '<k> comments not rendered (untrusted, edited, widening or signature)' \
    'comments not rendered (the events or comment-records read failed)' \
    'comment before approving' 'Adding or removing an approver'
  # The human PASS: what it waives and what it never does.
  _has "pull.md trust section" "$sec" 'human PASS' \
    'floor: <check>: waived: released by a trusted approver and unchanged since (human PASS)' \
    'for the operator: a release by a trusted approver holds until the title, the body or a trusted comment changes' \
    '`screen`' 'never waived' '`chars`' '`provenance`'
  # The in-work release, its STUCK and how to clear it.
  _has "pull.md trust section" "$sec" '`sow_hash`' \
    'statement of work changed since the plan (sow_hash <old> -> <new>)' \
    'revisions/r<N>/comments.md' '## Revision N+1' '/devagent:unstuck' \
    '/devagent:revise <project> --retier standard' 'delete `sow_hash`' 'kept'
  # Unsticking alone re-marks STUCK unless the anchor row was the stuck row.
  local fsec
  fsec="$(_flat <<<"$sec")"
  _has "pull.md trust section" "$fsec" \
    'marks the issue STUCK again unless the anchor row is now `draft` at `[ ]` or `[~]`' \
    'when the stuck row was the anchor row itself' '`--pending`' \
    'a deleted comment whose author is a trusted approver (or unknown, `?`)'
  _lacks "pull.md trust section" "$fsec" 'only clears the step: the next pull compares the same two hashes and marks the issue STUCK again.' \
    'a deleted comment by a trusted approver'
  # The read-failed skip: the read's line, and rule 0's.
  _has "pull.md trust section" "$sec" \
    'trust: the post-fetch read failed (<verb> exit <rc>); no comment is rendered and no release is honoured' \
    '(<verb> output malformed)' '`events`, `events-kinds` or `comment-records`' \
    'trust: sow_hash was not checked: the post-fetch read failed; the next pull with a working read checks it' \
    'trust: the post-fetch read failed; sow_hash records the text this pull passed, with no trusted comment, as the plan baseline' \
    'trust: sow_hash was not written: the post-fetch read failed; the next pull with a working read writes it'
  # The body-imitation note (#953 redmr).
  _has "pull.md trust section" "$sec" \
    "trust: the issue body holds a heading shaped like the comments section or a trusted comment; it is the issue author's text, not a trusted comment (spec §9.3)"
  # The not-honoured line a re-quarantine of a release prints.
  _has "pull.md trust section" "$fsec" 'trust: a release by a trusted approver is not honoured: <reason>'
  # The unlisted-steering lines.
  _has "pull.md trust section" "$sec" \
    "trust: steering key '<key>' is not listed in allowed_steering; not applied" \
    'trust: steering label <i> of <n> is not listed in allowed_steering; not applied'
  # revise.sh's log line counts only `### @` entries: the 0-comments line.
  _has "pull.md trust section" "$sec" 'revision <N+1> started, 0 comments to address' '`### @`'
  # The dies that write nothing.
  _has "pull.md" "$all" \
    'sow_hash is not one line of 64 lowercase hex digits: <path>; fix it, or delete it to accept the pulled text as the baseline' \
    'no canonical key for <repo>#<num>; nothing was written'
  _lacks "pull.md" "$all" 'Comments not rendered under trust' 'until #953' '#953 records' "#953's approved text"
  # The lines quoted above are the code's own.
  grep -qF 'trust: sow_hash was not checked: the post-fetch read failed; the next pull with a working read checks it' \
    "$PLUGIN_ROOT/scripts/lib/sow.sh"
  grep -qF 'trust: the post-fetch read failed; sow_hash records the text this pull passed, with no trusted comment, as the plan baseline' \
    "$PLUGIN_ROOT/scripts/lib/sow.sh"
  grep -qF 'trust: sow_hash was not written: the post-fetch read failed; the next pull with a working read writes it' \
    "$PLUGIN_ROOT/scripts/lib/sow.sh"
  grep -qF "trust: the issue body holds a heading shaped like the comments section or a trusted comment; it is the issue author's text, not a trusted comment (spec §9.3)" \
    "$PLUGIN_ROOT/scripts/pull.sh"
  grep -qF 'trust: the post-fetch read failed (%s); no comment is rendered and no release is honoured' \
    "$PLUGIN_ROOT/scripts/pull.sh"
  grep -qF 'waived: released by a trusted approver and unchanged since (human PASS)' "$PLUGIN_ROOT/scripts/lib/floor.sh"
  grep -qF 'trust: a release by a trusted approver is not honoured: %s' "$PLUGIN_ROOT/scripts/pull.sh"
  grep -qF 'for the operator: a release by a trusted approver holds until the title, the body or a trusted comment changes' \
    "$PLUGIN_ROOT/scripts/lib/floor.sh"
  grep -qF "is not listed in allowed_steering; not applied" "$PLUGIN_ROOT/scripts/pull.sh"
  grep -qF 'started, $k comments to address' "$PLUGIN_ROOT/scripts/revise.sh"
}

@test "docs: the changelog names #953" {
  local cl
  cl="$(changelog_text "$PLUGIN_ROOT")"
  [[ "$cl" == *"#953"* ]]
}

# --- #716: the provenance decision

README_MD="$PLUGIN_ROOT/README.md"

# _doc_sec <file> <start-re> <stop-re>: <file>'s lines from the first one
# matching <start-re> up to, not including, the next one matching <stop-re>.
# The patterns go through the environment, as _spec_sec's do.
_doc_sec() {
  _SA="$2" _SB="$3" awk '!on && $0 ~ ENVIRON["_SA"] { on = 1; print; next } on && $0 ~ ENVIRON["_SB"] { exit } on' "$1"
}

# _para <file> <text>: every paragraph of <file> (blank-line separated) that
# holds <text>, a fixed string, wherever the paragraph wraps.
_para() {
  _ST="$2" awk -v RS= '{ flat = $0; gsub(/[ \n]+/, " ", flat) } index(flat, ENVIRON["_ST"]) { print; print "" }' "$1"
}

# _first_col <header-cell>: stdin markdown → the first cell of each row of the
# table whose header row starts with <header-cell>, backticks kept.
_first_col() {
  awk -F'|' -v h="$1" '
    !on && /^\|/ { c = $2; gsub(/^ +| +$/, "", c); if (c == h) on = 1; next }
    on && /^\|[- |]+\|$/ { next }
    on && /^\|/ { c = $2; gsub(/^ +| +$/, "", c); print c; next }
    on { exit }'
}

# _prov_rules: the five rule names, one per line, in the order the detail
# grammar (refusals.sh, sourced by the caller) names them.
_prov_rules() {
  sed -E 's/^provenance \(fail\|unknown\) \(([a-z|]+)\).*$/\1/' <<<"$QUARANTINE_DETAIL_PROV_RE" | tr '|' '\n'
}

@test "docs: pull.md covers provenance (#716)" {
  local sec fsec all rules sample cell d n=0 one
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/refusals.sh"
  sec="$(awk '/^## Under a trust policy/ { on = 1; next } /^## / { on = 0 } on' "$PULL_MD")"
  fsec="$(_flat <<<"$sec")"
  all="$(_flat < "$PULL_MD")"
  # The step sits between the reads and the render.
  grep -Eq '^2\. \*\*The reads\.\*\*' <<<"$sec"
  grep -Eq '^3\. \*\*Provenance \(#716\)\.\*\*' <<<"$sec"
  grep -Eq '^4\. \*\*The render\.\*\*' <<<"$sec"
  # The rule table names the five rules, in the code's order.
  rules="$(_prov_rules)"
  [ "$(grep -c . <<<"$rules")" -eq 5 ]
  [ "$(_first_col Rule <<<"$sec" | tr -d '`')" = "$rules" ] \
    || { echo "pull.md's rule table: $(_first_col Rule <<<"$sec" | tr '\n' ' ')" >&2; return 1; }
  # The keys, the fallback, the marker's detail and the id lookup.
  _has "pull.md trust section" "$fsec" 'effective approval' '`trusted_approvers`' '`revoking`' \
    'approver_not_author' 'require_trusted_reporter' '`trusted_reporters`' \
    'provenance = "required"' 'provenance = "optional"' 'fallback=reporter' \
    'detail: provenance <fail|unknown> <rule>[ <cause>]' \
    'gh label list -R <repo> --json id,name'
  # The upgrade line is prose: the toml sample the suite loads never holds
  # the placeholder.
  _has "pull.md trust section" "$fsec" 'approval = { kind = "label", id = "<tracker id>" }'
  sample="$(awk '/^## Under a trust policy/ { on = 1 } on && /^```toml/ { f = 1; next } f && /^```/ { exit } f' "$PULL_MD")"
  [ -n "$sample" ]
  _lacks "pull.md's toml sample" "$sample" '<tracker id>'
  # What an operator must know: ties, the label's own name, the second
  # approver, single identity, the claim, and what a release is.
  _has "pull.md trust section" "$fsec" \
    'apply steering labels before the approval label, not in the same action' \
    'a name that starts `tier:`' 'a second approver is needed' \
    '`single_identity = true` with an empty `required_hardening`' \
    'never list the status `on_draft_start` moves an issue into in `revoking`' \
    'a floor quarantine included' "the marker carries the floor's token" \
    'prints `off`'
  # The release-exit table: a row for each rule's fail, and every detail it
  # names is one the marker grammar takes (`<rule>` standing for a rule).
  for one in $rules; do
    grep -qxF "\`provenance fail $one\`" < <(_first_col 'Marker detail' <<<"$sec") \
      || { echo "pull.md's release table lacks: provenance fail $one" >&2; return 1; }
  done
  while IFS= read -r cell; do
    while IFS= read -r d; do
      d="${d//<rule>/approval}"
      [[ "$d" =~ $QUARANTINE_DETAIL_RE ]] || { echo "not a marker detail: $d" >&2; return 1; }
      n=$((n + 1))
    done < <(grep -oE '`[^`]+`' <<<"$cell" | tr -d '`')
  done < <(_first_col 'Marker detail' <<<"$sec")
  [ "$n" -ge 9 ]
  # The coverage row: the fallback's reporter rule needs `created` too, and
  # only its own key turns the reporter rule off.
  cell="$(grep -F '| `provenance unknown <rule> coverage` |' <<<"$sec")"
  [ "$(grep -c . <<<"$cell")" -eq 1 ]
  _has "pull.md's coverage row" "$cell" 'unless the kind is `created`' \
    'for `independence`, `approver_not_author = false`' \
    'for `reporter`, `require_trusted_reporter = false`'
  # The read row: the fallback is no pass of its own.
  cell="$(grep -F '| `provenance unknown <rule> read` |' <<<"$sec")"
  [ "$(grep -c . <<<"$cell")" -eq 1 ]
  _has "pull.md's read row" "$cell" 'passes only when the creator is in `trusted_reporters`'
  _lacks "pull.md's read row" "$cell" 'instead of quarantining'
  # A release is one more approval: it can end one detail and meet the next.
  _has "pull.md trust section" "$fsec" 'A release is judged by every rule, like any other approval' \
    'it can end one detail and surface the next' \
    'ends `provenance fail unedited` and then fails `independence`'
  # `cause` belongs to an unknown result only.
  _has "pull.md trust section" "$fsec" '`cause` is `-` unless the result is `unknown`'
  # The die that writes nothing: the doc's words are the code's, and the
  # exit-1 list names it.
  _has "pull.md trust section" "$fsec" \
    'the provenance of <repo>#<num> could not be decided (exit <rc>); nothing was written'
  grep -qF 'die "the provenance of ${repo}#${num} could not be decided (exit $rc); nothing was written"' \
    "$PLUGIN_ROOT/scripts/pull.sh"
  _has "pull.md's exit-1 list" "$(_para "$PULL_MD" '- `1` under a trust policy, with nothing written' | _flat)" \
    'the provenance could not be decided'
  # The record line pull prints is the code's.
  grep -qF "printf 'trust: provenance %s\n' \"\$PROV_RECORD\"" "$PLUGIN_ROOT/scripts/pull.sh"
}

@test "docs: every provenance example line matches PROV_RECORD_RE" {
  local LC_ALL=C f line n
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/trust.sh"
  source "$PLUGIN_ROOT/scripts/lib/provenance.sh"
  [ -n "${PROV_RECORD_RE:-}" ]
  # Controls: the matcher takes a record the suite pins (tests/provenance-pull.bats's
  # NO_APPROVAL), and refuses it with one field dropped.
  line='QUARANTINE fail approval=fail unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=- mode=required'
  grep -qF "NO_APPROVAL='$line'" "$PLUGIN_ROOT/tests/provenance-pull.bats"
  [[ "$line" =~ $PROV_RECORD_RE ]]
  line="${line/ cause=-/}"
  [[ ! "$line" =~ $PROV_RECORD_RE ]]
  # Every `trust: provenance …` in the two docs, up to its closing backtick
  # or the end of its line, is a record.
  for f in "$PULL_MD" "$SPEC"; do
    n=0
    while IFS= read -r line; do
      line="${line#trust: provenance }"
      [[ "$line" =~ $PROV_RECORD_RE ]] || { echo "${f##*/}: not a record: $line" >&2; return 1; }
      n=$((n + 1))
    done < <(grep -oE 'trust: provenance [^`]*' "$f")
    [ "$n" -ge 2 ] || { echo "${f##*/}: $n example lines" >&2; return 1; }
  done
}

@test "docs: §8.2 carries the rules, the tie rule and the residuals" {
  local s82 f82 rules causes
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/refusals.sh"
  s82="$(_spec_sec '^#### The provenance decision \(#716\)' '^## 9\. ')"
  [ -n "$s82" ]
  # It is inside §8.2.
  [[ "$(_spec_sec '^### 8\.2 ' '^## 9\. ')" == *'#### The provenance decision (#716)'* ]]
  f82="$(_flat <<<"$s82")"
  # The five rules, in the code's order, and the causes of an unknown.
  rules="$(_prov_rules)"
  [ "$(grep -c . <<<"$rules")" -eq 5 ]
  [ "$(_first_col Rule <<<"$s82" | tr -d '`')" = "$rules" ] \
    || { echo "§8.2's rule table: $(_first_col Rule <<<"$s82" | tr '\n' ' ')" >&2; return 1; }
  causes="$(sed -E 's/^.*\( \(([a-z|]+)\)\)\?$/\1/' <<<"$QUARANTINE_DETAIL_PROV_RE" | tr '|' '\n' | sort)"
  [ "$(grep -c . <<<"$causes")" -eq 5 ]
  [ "$(_first_col Cause <<<"$s82" | tr -d '`' | sort)" = "$causes" ] \
    || { echo "§8.2's cause table: $(_first_col Cause <<<"$s82" | tr '\n' ' ')" >&2; return 1; }
  # The effective approval, the release and the files that hold the rules.
  _has "spec §8.2 provenance" "$f82" 'provenance.py' 'provenance.sh' '`provenance_decide`' \
    'effective approval' 'Ids are compared, never names' \
    "\`quarantine_state\`'s, sixth field included" 'a floor quarantine included' \
    '`RECORD_RE`' '`PROV_RECORD_RE`' '`provenance <fail|unknown> <rule>[ <cause>]`' \
    '`_quarantine_src_provenance`' "the marker carries the floor's token"
  # The tie rule.
  _has "spec §8.2 provenance" "$f82" 'Ties resolve against authority' "in the approval's own second" \
    'whatever their seq' 'a name that starts `tier:`' 'in the same action'
  # Who approves under a single identity; the claim.
  _has "spec §8.2 provenance" "$f82" '`single_identity = true` and an empty `required_hardening`' \
    'a worker that `trusted_approvers` also lists' \
    'the status `on_draft_start` moves an issue into must not be listed in `revoking`' 'a second approver is needed'
  # The mode, and a failed read.
  _has "spec §8.2 provenance" "$f82" 'provenance = "required"' 'provenance = "optional"' \
    '`fallback=reporter`' 'a failed `events` read quarantines in both modes' \
    'the provenance of <repo>#<num> could not be decided (exit <rc>); nothing was written' \
    'prints `off`'
  # `cause` belongs to an unknown result only.
  _has "spec §8.2 provenance" "$f82" '`cause` is `-` unless the result is `unknown`'
  # The residuals: a renamed label, clock skew, the deletion kinds and
  # GitHub's self-deletion.
  _has "spec §8.2 provenance" "$f82" 'rename a label already on the issue to a `tier:*` name' \
    '`allowed_steering` bounds it' 'Clock skew' 'REST' 'GraphQL' \
    'no deletion kind' 'deleted before the first pull' "#718's ship-time drift check" \
    "own deletion on GitHub stays #953's unmeasured residual"
}

@test "docs: the failed-read sentences name the optional fallback" {
  local home name text f cl
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/refusals.sh"
  cl="$(changelog_text "$PLUGIN_ROOT")"
  # The sentences #953 shipped are gone.
  _lacks "pull.md" "$(_flat < "$PULL_MD")" 'A failed post-fetch read does not stop pull (see below)'
  _lacks "spec" "$(_flat < "$SPEC")" 'A failed read never stops pull' 'Pull still continues'
  _lacks "the changelog" "$(_flat <<<"$cl")" 'A failed `events` or `comment-records` read renders no comment'
  # Every home of the claim names the mode that lets a failed read pass.
  for home in \
    "pull.md step 2|$(_doc_sec "$PULL_MD" '^2\. \*\*The reads\.\*\*' '^3\. \*\*')" \
    "pull.md failed-read block|$(_doc_sec "$PULL_MD" '^\*\*After a failed post-fetch read\.\*\*' '^## Exit codes')" \
    "spec §8.2 its own read|$(_para "$SPEC" '**Its own read.**')" \
    "spec §8.2 rule 0|$(_doc_sec "$SPEC" '^0\. \*\*The read failed\.\*\*' '^1\. \*\*No current step\.\*\*')" \
    "spec §9.3 failed-read bullet|$(_doc_sec "$SPEC" '^- After a failed post-fetch read' '^- The header values')" \
    "spec §3.5 sow_hash|$(_para "$SPEC" 'A pull whose post-fetch read failed')" \
    "the #953 changelog entry|$(_cl_entry '(#953)' 'renders no comment' <<<"$cl")"; do
    name="${home%%|*}" text="${home#*|}"
    [ -n "$text" ] || { echo "$name: not found" >&2; return 1; }
    _has "$name" "$(_flat <<<"$text")" 'provenance = "optional"'
  done
  # A failed `events` read quarantines whatever the mode.
  for f in "$(_doc_sec "$PULL_MD" '^\*\*After a failed post-fetch read\.\*\*' '^## Exit codes' | _flat)" \
           "$(_para "$SPEC" '**Its own read.**' | _flat)" \
           "$(_doc_sec "$SPEC" '^0\. \*\*The read failed\.\*\*' '^1\. \*\*No current step\.\*\*' | _flat)"; do
    _has "a failed-read home" "$f" 'a failed `events` read quarantines in both modes'
  done
  # pull.md says what each failed read costs, in the decider's own words.
  text="$(_doc_sec "$PULL_MD" '^\*\*After a failed post-fetch read\.\*\*' '^## Exit codes' | _flat)"
  _has "pull.md failed-read block" "$text" '`provenance unknown approval read`' \
    '`provenance unknown unedited read`' 'falls back to the reporter rule' '`fallback=reporter`' \
    '`trusted_reporters`' 'the provenance of <repo>#<num> could not be decided (exit <rc>); nothing was written'
  [[ 'provenance unknown approval read' =~ $QUARANTINE_DETAIL_RE ]]
  [[ 'provenance unknown unedited read' =~ $QUARANTINE_DETAIL_RE ]]
}

@test "docs: every home says an approver comment after approval quarantines until an approver approves again" {
  local home name text cl
  cl="$(changelog_text "$PLUGIN_ROOT")"
  # What #953 shipped is gone: such a comment does not open a revision on
  # the next pull, and releasing is not the moment to comment before.
  _lacks "pull.md" "$(_flat < "$PULL_MD")" 'opens a revision on the next re-pull' 'comment before releasing'
  _lacks "spec" "$(_flat < "$SPEC")" 'so the next re-pull opens a revision' 'comment before releasing'
  _lacks "the changelog" "$(_flat <<<"$cl")" 'comment after the plan opens a revision' 'comment before releasing'
  # Every home gives the path: the `unedited` quarantine first, then a new
  # approval by either route, then the revision.
  for home in \
    "pull.md trusted comments|$(_para "$PULL_MD" '**Trusted comments are part of the statement of work.**')" \
    "spec §8.2 trusted comments|$(_para "$SPEC" '**Trusted comments are part of the statement of work.**')" \
    "the #953 changelog entry|$(_cl_entry '(#953)' 'Operator notes' <<<"$cl")"; do
    name="${home%%|*}" text="${home#*|}"
    [ -n "$text" ] || { echo "$name: not found" >&2; return 1; }
    _has "$name" "$(_flat <<<"$text")" 'comment posted after the approval' '`unedited`' 'quarantines' \
      'approves again' 'releasing that quarantine' \
      'before a pull has quarantined the issue, by removing and re-applying the approval label' \
      'The first pull that passes after the new approval opens a revision' 'voids that release' \
      'comment before approving'
  done
}

@test "docs: §3.3, §3.8, §6.3 and §9.3 name the provenance decision (#716)" {
  local s33 s38 row0 s93 f
  # §3.3: the five files the decider stages, which are the five it clears.
  s33="$(_spec_sec '^### 3\.3 ' '^### 3\.4 ' | _flat)"
  _has "spec §3.3" "$s33" '`params.json`' '`actors.tsv`' '`approvers`' '`reporters`' '`provenance.record`'
  grep -qF 'rm -f "$d/params.json" "$d/actors.tsv" "$d/approvers" "$d/reporters" "$d/provenance.record"' \
    "$PLUGIN_ROOT/scripts/lib/provenance.sh"
  # §3.8: one label approval, for one scope, and what the keys drive.
  s38="$(awk '/^### 3.8 Trust policy/ { on = 1 } /^## 4\./ { on = 0 } on' "$SPEC" | _flat)"
  _has "spec §3.8" "$s38" 'a policy that lists a GitHub repo lists no other scope' \
    'A per-scope form of `approval` is future work' 'the status `on_draft_start` moves an issue into' \
    'gh label list -R <repo> --json id,name'
  # The lookup is stated once there: the paragraph was extended, not repeated.
  [ "$(grep -o 'gh label list' <<<"$s38" | grep -c .)" -eq 1 ]
  grep -qF "approval kind \"label\" takes one scope; this policy has" "$PLUGIN_ROOT/scripts/lib/trust_policy.py"
  # §6.3 row 0.
  row0="$(grep -E '^\| 0 \| `/devagent:pull` \|' "$SPEC")"
  _has "spec §6.3 row 0" "$row0" "decides the issue's provenance" '`provenance`' '#716'
  # §9.3: the detail grammar's provenance form, and the verdict a second source.
  s93="$(_spec_sec '^### 9\.3 ' '^### 9\.3\.1 ' | _flat)"
  _has "spec §9.3" "$s93" '`provenance <fail|unknown> <rule>[ <cause>]`' \
    'The second source is the provenance decision'
  # The form the docs give is the grammar's: a rule's fail, an unknown with
  # its cause, and nothing else.
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/refusals.sh"
  for f in 'provenance fail steering' 'provenance unknown independence coverage'; do
    [[ "$f" =~ $QUARANTINE_DETAIL_RE ]] || { echo "not a marker detail: $f" >&2; return 1; }
  done
  for f in 'provenance pass approval' 'provenance unknown screen read' 'provenance unknown approval outage'; do
    [[ ! "$f" =~ $QUARANTINE_DETAIL_RE ]] || { echo "taken as a marker detail: $f" >&2; return 1; }
  done
}

@test "docs: requirements FR-98 and FR-101 count the provenance check and approvals as delivered (#716)" {
  local req
  req="$(tr '\n' ' ' < "$PLUGIN_ROOT/docs/requirements.md" | tr -s ' ')"
  _has requirements.md "$req" 'a deterministic floor, a provenance check from tracker history, and a screen' \
    'that holds no tools; missing history counts as unknown and quarantines.' \
    'counts a release or an approval only from a trusted approver who is not a worker identity' \
    '(planned) counts a widening of bounds the same way'
  _lacks requirements.md "$req" '(planned) a provenance check' '(planned) missing history' \
    '(planned) counts an approval'
}

@test "docs: README names approval and provenance" {
  local sec
  sec="$(awk '/^## Trust policy/ { on = 1; next } /^## / { on = 0 } on' "$README_MD" | _flat)"
  [ -n "$sec" ]
  _has "README's Trust policy section" "$sec" '`approval`' 'provenance' '`commands/pull.md`' '§8.2'
}

@test "docs: the changelog names #716" {
  local cl entry
  cl="$(changelog_text "$PLUGIN_ROOT")"
  # The entry whose head names #716, wherever a release has moved it: from
  # its `- **` line up to the next entry or heading.
  entry="$(awk '/^- \*\*/ { on = 0 } /^## / { on = 0 } /^- \*\*Changed \(breaking\): / && /#716/ { on = 1 } on' <<<"$cl")"
  [ -n "$entry" ] || { echo "no 'Changed (breaking)' entry names #716" >&2; return 1; }
  # The Break is the required key: a policy without it is refused everywhere.
  _has "the #716 changelog entry" "$(_flat <<<"$entry")" \
    'Breaking: a trust policy with no `approval` is refused at every entry point (exit 9) and fails `/devagent:doctor`' \
    'approval = { kind = "label", id = "<tracker id>" }' 'gh label list -R <repo> --json id,name' \
    '`provenance`' 'provenance = "optional"'
  run python3 "$PLUGIN_ROOT/scripts/changelog.py" check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "docs: §3.8 states screen_model's rule (#717)" {
  [ "$(_default_cell screen_model)" = required ] || { echo "screen_model: $(_default_cell screen_model)" >&2; return 1; }
  local sec want
  sec="$(awk '/^### 3.8 Trust policy/ { on = 1 } /^## 4\./ { on = 0 } on' "$SPEC")"
  for want in '**`screen_model` (#717).**' 'screen_model = "off"' '[A-Za-z0-9][A-Za-z0-9._:\[\]-]{0,63}' \
              'screen_model must be set (a model name, or "off")' "is not a model name"; do
    [[ "$sec" == *"$want"* ]] || { echo "§3.8 lacks: $want" >&2; return 1; }
  done
  # The shape in the spec is the loader's.
  grep -qF 'SCREEN_MODEL_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:\[\]-]{0,63}")' "$PLUGIN_ROOT/scripts/lib/trust_policy.py"
}

# ---- #717: the screen ------------------------------------------------------------

@test "docs: pull.md covers the screen (#717)" {
  local pm
  pm="$(_flat < "$PLUGIN_ROOT/commands/pull.md")"
  _has pull.md "$pm" '**The screen (#717).**' 'The floor and the provenance decision are the protection that stays' \
    'a screener the ticket persuades can print a well-formed PASS' 'measured closed on CLI 2.1.334' \
    're-measured by hand on every CLI upgrade' 'Accepted residuals' 'built-in plugins' 'messaging socket' \
    'managed settings delivered by a server' 'unchanged-candidate skip' 'Git Bash, macOS' \
    'user settings are measured from the debug log only' 'any entry in the managed location' \
    'Host faults refuse, and label nothing' 'Two tokens, both exit 6' 'a trusted approver removes the label' \
    'Treat `nonce`, `grammar` and `envelope` as suspect' 'Use sonnet' \
    'GNU `timeout`, `od`' "The screen's own bound is about 110 s" 'A raised `size_cap`' \
    '**Upgrading to #717.**' 'screen_model = "off"' "#718's egress check is not yet in place"
  _lacks pull.md "$pm" 'enforced by the flags' 'egress preflight still holds'
}

@test "docs: no egress claim before #718 (#717)" {
  local f
  for f in commands/pull.md README.md; do
    ! grep -qiE 'egress (preflight|check)s? (still )?hold' "$PLUGIN_ROOT/$f" || { echo "$f claims an egress check" >&2; return 1; }
  done
}

@test "docs: §9.3 has three detail forms and the screen source (#717)" {
  local s93
  s93="$(_spec_sec '^### 9\.3 ' '^### 9\.3\.1 ' | _flat)"
  _has "spec §9.3" "$s93" 'which has three forms' '`screen q<n> <code>` or `screen-failed <cause>`' \
    '**The screen (#717).** The fourth verdict source, `_quarantine_src_screen`' \
    '(floor, provenance, seam, screen)' 'SKIPPED unchanged' 'SKIPPED human-pass' 'An `unchanged` skip is not persisted'
  _lacks "spec §9.3" "$s93" 'which has two forms'
  # Every code the spec lists is the parser's.
  local q c
  while read -r q c; do
    [[ "$s93" == *"\`$c\`"* ]] || { echo "§9.3 lacks code $c" >&2; return 1; }
  done < <(python3 -I "$PLUGIN_ROOT/scripts/lib/screen_parse.py" codes)
}

@test "docs: §8.2 no longer says the seam emulates the screen (#717)" {
  run ! grep -q 'Until #717' "$SPEC"
  run ! grep -q 'the screen is emulated by' "$SPEC"
  grep -qF 'makes no call and records `SKIPPED human-pass`' "$SPEC"
}

@test "docs: §3.5 lists screen.md, §3.3 the .screen sidecar, §7.4 the policy's model (#717)" {
  grep -qE '^├── screen\.md +# #717' "$SPEC"
  local s33 s74
  s33="$(_spec_sec '^### 3\.3 ' '^### 3\.4 ' | _flat)"
  _has "spec §3.3" "$s33" '`issue.md.screen`' 'plus `screen.md` when the screen ran (#717)'
  s74="$(_spec_sec '^### 7\.4 ' '^### 7\.5 ' | _flat)"
  _has "spec §7.4" "$s74" "its model is the trust policy's \`screen_model\` alone"
  grep -qE '^\| 0 \| `/devagent:pull` \|.*the screen \(#717\)' "$SPEC"
}

@test "docs: requirements count the screen as delivered (#717)" {
  local req
  req="$(tr '\n' ' ' < "$PLUGIN_ROOT/docs/requirements.md" | tr -s ' ')"
  _has requirements.md "$req" 'and a screen by an isolated model session that holds no tools' \
    'the model screen can add a quarantine but never remove one.'
  _lacks requirements.md "$req" '(planned) a screen' '(planned) the model screen'
}

@test "docs: every screen example line matches its regex (#717)" {
  local ex="$BATS_TEST_TMPDIR/example.md" prov
  awk '/^\*\*The screen \(#717\)\.\*\* The fourth verdict source/ { on = 1 } on && /^```$/ { n++; next } on && n == 1 { print } n == 2 { exit }' \
    "$SPEC" > "$ex"
  [ "$(head -n 1 "$ex")" = "devagent-screen-record 1" ]
  prov="$(sed -n 's/^provenance //p' "$ex")"
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/provenance.sh"
  [[ "$prov" =~ $PROV_RECORD_RE ]]
  python3 "$PLUGIN_ROOT/tests/fixtures/screen-record-check.py" "$ex" "$prov"
  # The lines pull.md says pull prints are screen.sh's.
  local l
  for l in 'trust: screen PASS rubric=%s model=%s size=%s' 'trust: screen QUARANTINE %s' \
           'trust: screen skipped (human PASS: released by a trusted approver and unchanged since)' \
           'trust: screen skipped (unchanged since the PASS screen.md records)' 'trust: screen off (screen_model = "off")'; do
    grep -qF "$l" "$PLUGIN_ROOT/scripts/lib/screen.sh" || { echo "screen.sh lacks: $l" >&2; return 1; }
  done
}

@test "docs: the changelog names #717 and its break (#717)" {
  local cl; cl="$(changelog_text "$PLUGIN_ROOT")"
  [[ "$cl" == *'(#717)'* ]]
  [[ "$cl" == *'Breaking: a trust policy with no `screen_model` is refused'* ]]
}

@test "docs: pull.md, resume.md, switch.md and spec §3.3 say a quarantined active issue is refused, and how the hold ends (#1280)" {
  local c text
  for c in pull resume switch; do
    # without the heading, which holds two of the terms itself
    text="$(_doc_sec "$PLUGIN_ROOT/commands/$c.md" '^## A quarantined active issue' '^## ' | tail -n +2 | _flat)"
    _has "$c" "$text" 'active issue' quarantine quarantine-refused 're-applies' 'label on the tracker' \
      'stop and report' '`/devagent:pull <project> <n>`' 'the tracker is never read' '`QUARANTINE` file' \
      'committed and pushed' || return 1
    # switch refuses a pinned session, so only the other two offer the pin
    [ "$c" = switch ] || _has "$c" "$text" 'Keep it set for every later command' || return 1
  done
  _has spec "$(_para "$SPEC" 'The snapshot/restore helpers' | _flat)" 'active issue' quarantine quarantine-refused
}

# ---- #719: the claim at pull ---------------------------------------------------

@test "docs: pull.md's claim message equals claim_message held (#719)" {
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/refusals.sh"
  local want
  want="$(claim_message held '<key>' '<backend>:<id>')"
  [ "$(awk '/^```text/ { f = 1; b = ""; next } f && /^```/ { f = 0; if (b ~ /^CLAIMED ELSEWHERE/) { printf "%s", b; exit } } f { b = b $0 "\n" }' \
    "$PULL_MD")" = "$want" ]
}

@test "docs: no home calls exit 8 reserved or FR-104 planned (#719)" {
  local codes fr
  codes="$(awk '/^\*\*Exit codes\.\*\*/ { on = 1 } on && /^$/ { exit } on' "$SPEC" | _flat)"
  _has "spec §3.8 exit codes" "$codes" '8 is the claim'
  _lacks "spec §3.8 exit codes" "$codes" 'reserved'
  _lacks "pull.md's row and action for 8" "$(grep -E '^(\| 8 \||- `8` →)' "$PULL_MD")" 'reserved'
  fr="$(awk '/^- FR-104:/ { on = 1; print; next } /^- FR-/ { on = 0 } on' "$PLUGIN_ROOT/docs/requirements.md" | _flat)"
  _has "FR-104" "$fr" 'claims an issue on the tracker at pull'
  _lacks "FR-104" "$fr" 'lanned'
}

@test "docs: spec and pull.md say fork_only does not stop the claim label (#719)" {
  _has "spec §8.2 claim" "$(_spec_sec '^#### The claim at pull' '^## 9\. ' | _flat)" \
    '`fork_only` skips only the courtesy' 'CLAIM_VERIFY_READS' '`[claims]`' '`unowned`'
  _has "pull.md trust section" \
    "$(awk '/^## Under a trust policy/ { on = 1; next } /^## / { on = 0 } on' "$PULL_MD" | _flat)" \
    '`fork_only` does not stop the claim label'
}
