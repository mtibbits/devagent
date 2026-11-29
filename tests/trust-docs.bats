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
  # The statement of work holds trusted comments, and the domain follows the policy.
  _has "spec §8.2" "$s82" 'comment before releasing' 'voids that release' \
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
    'comment before releasing' 'Adding or removing an approver'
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
  [ -f "$PLUGIN_ROOT/changelog.d/953.md" ]
}
