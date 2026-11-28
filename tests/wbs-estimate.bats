#!/usr/bin/env bats
# #754: the step-7 entry point, `wbs-estimate.sh confirm [project] [issue-id]`:
# copy the plan's confirmed estimate onto the issue's WBS.md leaf through the
# one write path (scripts/lib/wbs-estimate.py), with provenance keys and the
# ownership record.

bats_require_minimum_version 1.5.0   # run --separate-stderr

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
. "$(dirname "$BATS_TEST_FILENAME")/lib/hermetic-env.bash"
. "$(dirname "$BATS_TEST_FILENAME")/helpers/devdoc-repo.bash"

FIX="$REPO/tests/fixtures/plan-estimate"
HDR='{"devagent_wbs_ownership": 1}'

setup() {
  TMPROOT="$(mktemp -d)"
  TMPDEV="$TMPROOT/devdoc"
  mkdir -p "$TMPDEV" "$TMPROOT/src"
  export HOME="$TMPROOT/home"
  mkdir -p "$HOME/.claude/devagent/state" "$HOME/.claude/devagent/secrets"
  cat > "$HOME/.claude/devagent/config.toml" <<EOF
[defaults]
checklist_template = "standard"

[project.testproj]
source_dir = "$TMPROOT/src"
devdoc_dir = "$TMPDEV"

[project.testproj.issue_source]
backend = "github"
repo    = "acme/testproj"
EOF
  export TMPROOT
  W="$TMPDEV/WBS.md"
  R="$TMPDEV/WBS-ownership.jsonl"
  E="$REPO/scripts/wbs-estimate.sh"
  _issue Issue-7 "$FIX/confirmed-same.md"
}

teardown() { rm -rf "$TMPROOT"; }

# _issue <id> [plan-file]: the issue dir, a checklist with a Log section, and
# its imPlan.md (none when no plan file is given).
_issue() {
  mkdir -p "$TMPDEV/$1"
  printf '# %s\n\n## Revision 1\n\n- [x]  0. pull\n- [ ]  7. tighten\n\n## Log\n' "$1" \
    > "$TMPDEV/$1/checklist.md"
  [ -z "${2:-}" ] || cp "$2" "$TMPDEV/$1/imPlan.md"
}

_plan() {  # _plan <id> <confirmed block body>
  printf '# p\n\n## Scope evaluation\n\n### Size estimate\n\n- Estimate (confirmed): {%s}\n' "$2" \
    > "$TMPDEV/$1/imPlan.md"
}

_confirm() { run --separate-stderr bash "$E" confirm testproj "${1:-Issue-7}"; }

_logged() { grep -F "wbs_estimate: $1" "$TMPDEV/${2:-Issue-7}/checklist.md"; }

@test "step-7 copy: range, token value and both provenance keys; record written (#754)" {
  printf '# testproj WBS\n\nprose {not: meta}\n\n- [ ] Epic {est: 2w}\n  - [ ] Seven {issue: Issue-7,est:?w ,  owner: @me}\n' > "$W"
  printf '# testproj WBS\n\nprose {not: meta}\n\n- [ ] Epic {est: 2w}\n  - [ ] Seven {issue: Issue-7,est:8h ,  owner: @me, est_src: confirmed, tok: 0.5M, tok_src: confirmed}\n' > "$TMPROOT/expected"
  _confirm
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  cmp "$W" "$TMPROOT/expected"
  [ "$(cat "$R")" = "$HDR
{\"issue\": \"Issue-7\", \"key\": \"est\", \"value\": \"8h\", \"src\": \"confirmed\"}
{\"issue\": \"Issue-7\", \"key\": \"tok\", \"value\": \"0.5M\", \"src\": \"confirmed\"}" ]
  [[ "$stderr" == *"wbs estimate: Issue-7: est set to '8h' (confirmed)"* ]]
  _logged "Issue-7: tok set to '0.5M' (confirmed)"
}

@test "revision: a second confirmed estimate replaces an untouched confirmed value (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: 4-6h, est_src: confirmed}\n' > "$W"
  printf '%s\n%s\n' "$HDR" '{"issue": "Issue-7", "key": "est", "value": "4-6h", "src": "confirmed"}' > "$R"
  cp "$FIX/two-revisions.md" "$TMPDEV/Issue-7/imPlan.md"
  _confirm
  [ "$status" -eq 0 ]
  [ "$(cat "$W")" = "# t

- [ ] Seven {issue: Issue-7, est: 2-3d, est_src: confirmed, tok: 30-40M, tok_src: confirmed}" ]
  grep -qxF '{"issue": "Issue-7", "key": "est", "value": "2-3d", "src": "confirmed"}' "$R"
}

@test "mixed leaf: only tok is written; an operator est is byte-identical and kept (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: 1w}\n' > "$W"
  _confirm
  [ "$status" -eq 0 ]
  [ "$(cat "$W")" = "# t

- [ ] Seven {issue: Issue-7, est: 1w, tok: 0.5M, tok_src: confirmed}" ]
  [[ "$stderr" == *"Issue-7: est kept '1w' (operator-owned: no est_src); not replaced by '8h'"* ]]
  _logged "Issue-7: est kept '1w'"
  run python3 -c "
import importlib.util,sys
s=importlib.util.spec_from_file_location('p','$REPO/scripts/lib/wbs-parser.py');p=importlib.util.module_from_spec(s);s.loader.exec_module(p)
m=p.parse_file('$W')['children'][0]['meta']
print(p.estimate_provenance(m,'est'), p.estimate_provenance(m,'tok'))"
  [ "$output" = "(None, False) ('confirmed', False)" ]
}

@test "operator values: 1w, 20pr and free text are kept, printed and logged (#754)" {
  local v
  for v in 1w 20pr '"maybe three days"'; do
    printf '# t\n\n- [ ] Seven {issue: Issue-7, est: %s, tok: 9M}\n' "$v" > "$W"
    cp "$W" "$TMPROOT/before"
    _confirm
    [ "$status" -eq 0 ]
    cmp "$W" "$TMPROOT/before"
    [[ "$stderr" == *"Issue-7: est kept '${v//\"/}' (operator-owned: no est_src)"* ]]
    [[ "$stderr" == *"Issue-7: tok kept '9M'"* ]]
  done
  [ "$(grep -c 'wbs_estimate: Issue-7: est kept' "$TMPDEV/Issue-7/checklist.md")" -eq 3 ]
}

@test "orphan: a provenance key with no record entry keeps its value (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: 1-2h, est_src: confirmed}\n' > "$W"
  cp "$W" "$TMPROOT/before"
  _plan Issue-7 'est: 8h'
  _confirm
  [ "$status" -eq 0 ]
  cmp "$W" "$TMPROOT/before"
  [[ "$stderr" == *"Issue-7: est_src: confirmed has no record entry"* ]]
  [[ "$stderr" == *"Issue-7: est kept '1-2h' (operator-owned: est_src has no record entry); not replaced by '8h'"* ]]
}

@test "hand edit after a copy: the next copy removes the provenance key (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  _plan Issue-7 'est: 8h'
  _confirm
  [ "$status" -eq 0 ]
  sed -i 's/est: 8h/est: 12h/' "$W"
  _plan Issue-7 'est: 9h'
  _confirm
  [ "$status" -eq 0 ]
  [ "$(cat "$W")" = "# t

- [ ] Seven {issue: Issue-7, est: 12h}" ]
  [ "$(cat "$R")" = "$HDR" ]
  [[ "$stderr" == *"Issue-7: est edited by hand (recorded '8h', found '12h'); est_src removed, value kept"* ]]
}

@test "placeholder reset: the key is written again (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w, est_src: confirmed}\n' > "$W"
  printf '%s\n%s\n' "$HDR" '{"issue": "Issue-7", "key": "est", "value": "4h", "src": "confirmed"}' > "$R"
  _plan Issue-7 'est: 8h'
  _confirm
  [ "$status" -eq 0 ]
  [ "$(cat "$W")" = "# t

- [ ] Seven {issue: Issue-7, est: 8h, est_src: confirmed}" ]
  grep -qxF '{"issue": "Issue-7", "key": "est", "value": "8h", "src": "confirmed"}' "$R"
}

@test "missing leaf: added under Unassigned (#754)" {
  printf '# t\n\n- [ ] Other {issue: Issue-1}\n' > "$W"
  _confirm
  [ "$status" -eq 0 ]
  [ "$(cat "$W")" = "# t

- [ ] Other {issue: Issue-1}
- [ ] Unassigned
  - [~] Issue-7 {issue: Issue-7, est: 8h, est_src: confirmed, tok: 0.5M, tok_src: confirmed, status_src: checklist}" ]
}

@test "issue node with children, and duplicate rows: one message, nothing written (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n  - [ ] sub\n' > "$W"
  cp "$W" "$TMPROOT/before"
  _confirm
  [ "$status" -eq 0 ]
  cmp "$W" "$TMPROOT/before"; [ ! -e "$R" ]
  [ "$stderr" = "wbs estimate: Issue-7: the issue's row (line 3) has children; no estimate key written" ]
  printf '# t\n\n- [ ] A {issue: Issue-7, est: ?w}\n- [ ] B {issue: Issue-7, est: ?w}\n' > "$W"
  cp "$W" "$TMPROOT/before"
  _confirm
  [ "$status" -eq 0 ]
  cmp "$W" "$TMPROOT/before"; [ ! -e "$R" ]
  [ "$stderr" = "wbs estimate: Issue-7: 2 rows name this issue (lines 3, 4); no estimate key written" ]
}

@test "no WBS.md: silent exit 0 (#754)" {
  _confirm
  [ "$status" -eq 0 ]
  [ -z "$stderr" ] && [ -z "$output" ]
  [ ! -e "$W" ] && [ ! -e "$R" ]
}

@test "research tier: a scope-only plan copies nothing (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  cp "$W" "$TMPROOT/before"
  cp "$FIX/scope-only.md" "$TMPDEV/Issue-7/imPlan.md"
  _confirm
  [ "$status" -eq 0 ]
  cmp "$W" "$TMPROOT/before"; [ ! -e "$R" ]
  [[ "$stderr" == *"Issue-7: no confirmed estimate in imPlan.md (the deciding line is a scope estimate); nothing to copy"* ]]
}

@test "malformed estimate line on the confirmed line: exit 3, both files byte-identical (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  cp "$W" "$TMPROOT/before"
  local body
  for body in 'est: 3 days, tok: 12' 'est: 4h, tok: 12'; do
    _plan Issue-7 "$body"
    _confirm
    [ "$status" -eq 3 ] || { echo "$body: $status $stderr"; false; }
    cmp "$W" "$TMPROOT/before"; [ ! -e "$R" ]
    [[ "$stderr" == *"imPlan.md line 7"* ]]
  done
  printf '# p\n\n### Size estimate\n\n- estimate (Confirmed) est 3-5h\n' > "$TMPDEV/Issue-7/imPlan.md"
  _confirm
  [ "$status" -eq 3 ]
  cmp "$W" "$TMPROOT/before"
}

@test "plan-bad on a scope line exits 1 and logs skipped (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  cp "$W" "$TMPROOT/before"
  cp "$FIX/near-miss.md" "$TMPDEV/Issue-7/imPlan.md"
  _confirm
  [ "$status" -eq 1 ]
  cmp "$W" "$TMPROOT/before"
  _logged "skipped (Issue-7: imPlan.md line 1 is not a readable estimate line"
  grep -qF "; re-run: bash $REPO/scripts/wbs-estimate.sh confirm testproj Issue-7" "$TMPDEV/Issue-7/checklist.md"
}

@test "unreadable record: exit 1, nothing written, the record's bytes kept (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  cp "$W" "$TMPROOT/before"
  printf '<<<<<<< HEAD\n' > "$R"
  _confirm
  [ "$status" -eq 1 ]
  cmp "$W" "$TMPROOT/before"
  [ "$(cat "$R")" = "<<<<<<< HEAD" ]
  [[ "$stderr" == *"ownership record $R is unreadable ("* ]]
  _logged "skipped ("
}

@test "record-unreadable remedy, untracked: delete it, then confirm writes (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  printf 'junk\n' > "$R"
  _confirm
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"delete it; every devagent-written estimate key then reads as operator-owned (orphan) until reset to ?w"* ]]
  rm "$R"
  _confirm
  [ "$status" -eq 0 ]
  grep -qxF '{"issue": "Issue-7", "key": "est", "value": "8h", "src": "confirmed"}' "$R"
}

@test "record-unreadable remedy, tracked: the printed checkout restores it, then confirm writes (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  printf '%s\n' "$HDR" > "$R"
  ( cd "$TMPDEV" && git init -q && git config user.email t@example.com && git config user.name T \
    && git add -A && git commit -q -m seed )
  printf 'junk\n' > "$R"
  _confirm
  [ "$status" -eq 1 ]
  local remedy="restore it with: git -C $TMPDEV checkout -- WBS-ownership.jsonl"
  [[ "$stderr" == *"$remedy (entries written since the last devDoc commit are lost; their keys read as orphans until reset to ?w)"* ]]
  git -C "$TMPDEV" checkout -- WBS-ownership.jsonl
  [ "$(cat "$R")" = "$HDR" ]
  _confirm
  [ "$status" -eq 0 ]
  grep -qxF '{"issue": "Issue-7", "key": "est", "value": "8h", "src": "confirmed"}' "$R"
}

@test "held lock: exit 1, nothing written, skipped logged (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  cp "$W" "$TMPROOT/before"
  devdoc_lock_stub_holder "$TMPDEV" Issue-99
  DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run --separate-stderr bash "$E" confirm testproj Issue-7
  [ "$status" -eq 1 ]
  cmp "$W" "$TMPROOT/before"; [ ! -e "$R" ]
  _logged "skipped (devdoc lock not taken)"
}

@test "usage: a flag, an unknown subcommand, a third positional, and wbs.sh estimate exit 2 (#754)" {
  run bash "$E" confirm --offline; [ "$status" -eq 2 ]; [[ "$output" == *"usage: wbs-estimate.sh confirm [project] [issue-id]"* ]]
  run bash "$E" plan testproj; [ "$status" -eq 2 ]
  run bash "$E"; [ "$status" -eq 2 ]
  run bash "$E" confirm testproj Issue-7 extra; [ "$status" -eq 2 ]
  run bash "$E" confirm nosuch Issue-7; [ "$status" -eq 2 ]
  run bash "$REPO/scripts/wbs.sh" estimate testproj; [ "$status" -eq 2 ]
}

@test "portfolio round trip: the written leaf's est.src is confirmed (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  _confirm
  [ "$status" -eq 0 ]
  run bash "$REPO/scripts/portfolio.sh" --out "$TMPROOT/p.json"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  run python3 -c "
import json
d=json.load(open('$TMPROOT/p.json'))
n=[n for p in d['projects'] for n in p['nodes'] if n.get('issue')=='Issue-7'][0]
print(n['est']['src'], n['est']['raw'], n['meta_unknown_keys'])"
  [ "$output" = "confirmed 8h []" ]
}

@test "rekey then copy: an issue-less derived leaf gains issue:, and confirm replaces it (#754)" {
  printf '# t\n\n- [ ] Epic\n  - [ ] Write docs {issue: Issue-7, est: 1-2h, est_src: derived}\n' > "$W"
  printf '%s\n%s\n' "$HDR" '{"path": ["Epic", "Write docs"], "key": "est", "value": "1-2h", "src": "derived"}' > "$R"
  _plan Issue-7 'est: 8h'
  _confirm
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"no record entry"* ]]
  [[ "$stderr" == *"Issue-7: est record entry re-keyed from path 'Epic > Write docs'"* ]]
  [[ "$stderr" == *"Issue-7: est replaced '1-2h' with '8h' (confirmed)"* ]]
  [ "$(sed -n 4p "$W")" = "  - [ ] Write docs {issue: Issue-7, est: 8h, est_src: confirmed}" ]
}

@test "non-ASCII kept value on a cp1252 stderr: exit 0 (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: "drei Tage \xc3\xa4"}\n' > "$W"
  PYTHONIOENCODING=cp1252 run --separate-stderr bash "$E" confirm testproj Issue-7
  [ "$status" -eq 0 ]
  [[ "$stderr" == *'drei Tage \xe4'* ]]
  grep -qF "est kept 'drei Tage ä'" "$TMPDEV/Issue-7/checklist.md"
}

@test "missing checklist warns, exit 0 (#754)" {
  printf '# t\n\n- [ ] Seven {issue: Issue-7, est: ?w}\n' > "$W"
  rm "$TMPDEV/Issue-7/checklist.md"
  _confirm
  [ "$status" -eq 0 ]
  [ "$(sed -n 3p "$W")" = "- [ ] Seven {issue: Issue-7, est: 8h, est_src: confirmed, tok: 0.5M, tok_src: confirmed}" ]
  [[ "$stderr" == *"wbs estimate: WARNING: could not log to $TMPDEV/Issue-7/checklist.md"* ]]
}

@test "sources helper: an Issue-PROJ-12 leaf is found for Issue-12 (no duplicate added) (#754)" {
  python3 "$REPO/scripts/lib/_toml.py" set "$HOME/.claude/devagent/config.toml" \
    project.testproj.issue_source.backend '"jira"'
  python3 "$REPO/scripts/lib/_toml.py" set "$HOME/.claude/devagent/config.toml" \
    project.testproj.issue_source.repo '"PROJ"'
  python3 "$REPO/scripts/lib/_toml.py" set "$HOME/.claude/devagent/config.toml" \
    project.testproj.issue_source.dir_prefix '"Issue-"'
  _issue Issue-12 "$FIX/confirmed-same.md"
  printf '# t\n\n- [ ] Twelve {issue: Issue-PROJ-12, est: ?w}\n' > "$W"
  _confirm Issue-12
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$(grep -c 'Issue-' "$W")" -eq 1 ]
  [ "$(sed -n 3p "$W")" = "- [ ] Twelve {issue: Issue-PROJ-12, est: 8h, est_src: confirmed, tok: 0.5M, tok_src: confirmed}" ]
  grep -qF '"issue": "Issue-PROJ-12"' "$R"
}

# --- Task 7: tighten runs the copy -------------------------------------------------

LINE='   bash "${CLAUDE_PLUGIN_ROOT}/scripts/wbs-estimate.sh" confirm "$project" "$ISSUE_ID"'

@test "tighten.md invokes the step-7 entry point, after item 4 and before Completion handoff (#754)" {
  local f="$REPO/commands/tighten.md" at item4 handoff
  [ "$(grep -cxF "$LINE" "$f")" -eq 1 ]
  at="$(grep -nxF "$LINE" "$f" | cut -d: -f1)"
  item4="$(grep -n '^4\. ' "$f" | head -n 1 | cut -d: -f1)"
  handoff="$(grep -n '^## Completion handoff' "$f" | cut -d: -f1)"
  [ "$item4" -lt "$at" ] && [ "$at" -lt "$handoff" ]
}

@test "tighten.md's copy line runs as written (#754)" {
  printf '# testproj WBS\n\nprose {not: meta}\n\n- [ ] Epic {est: 2w}\n  - [ ] Seven {issue: Issue-7,est:?w ,  owner: @me}\n' > "$W"
  printf '# testproj WBS\n\nprose {not: meta}\n\n- [ ] Epic {est: 2w}\n  - [ ] Seven {issue: Issue-7,est:8h ,  owner: @me, est_src: confirmed, tok: 0.5M, tok_src: confirmed}\n' > "$TMPROOT/expected"
  local line
  line="$(grep -xF "$LINE" "$REPO/commands/tighten.md")"
  CLAUDE_PLUGIN_ROOT="$REPO" project=testproj ISSUE_ID=Issue-7 run bash -c "$line"
  [ "$status" -eq 0 ]
  cmp "$W" "$TMPROOT/expected"
}

@test "tighten.md maps the entry point's exits (#754)" {
  local item
  item="$(sed -n '/^5\. /,/^## /p' "$REPO/commands/tighten.md" | tr -s ' \n' '  ')"
  [[ "$item" == *"600000"* ]]
  [[ "$item" == *"Exit 0 continues"* ]]
  [[ "$item" == *"exit 1"*"proceeds"* ]]
  [[ "$item" == *"exit 3"* ]]
  [[ "$item" == *"Exit 2, a second 3, or a trust or quarantine code"*"STOP"* ]]
  [[ "$item" == *"tests/wbs-estimate.bats"* ]]
}

@test "core-tighten names the copy and what a skipped step leaves (#754)" {
  local f="$REPO/skills/core-tighten/SKILL.md"
  grep -qF 'wbs-estimate.sh' "$f"
  grep -qF 'WBS.md' "$f"
  sed -n '/^## Skipping policy/,/^## /p' "$f" | tr -s ' \n' '  ' | grep -qF 'no `wbs_estimate` line'
}
