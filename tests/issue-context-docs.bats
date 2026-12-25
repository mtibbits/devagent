#!/usr/bin/env bats
# tests/issue-context-docs.bats — #751: every model-run step takes its issue's
# tree, branch, baseline and pending review comments from issue-context.sh. This
# pins the instruction text: no step names source_dir or the state file as the
# place to read them, every call names the project and the issue, and every caller
# says what it does when the call fails. The command itself is tested in
# tests/issue-context.bats.

load 'lib/rounds-docs'   # _flat and _in

ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
CALL='bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>'

# The instruction files the sweep reads.
FILES=(
  docs/checking-dispatch-contract.md
  docs/draft-dispatch-contract.md
  agents/plan-improver.md
  skills/core-redmr/SKILL.md
  skills/core-preship/SKILL.md
  skills/core-improve/SKILL.md
  commands/quality.md
  commands/implement.md
  commands/document.md
  skills/core-document-actual-work/SKILL.md
  commands/review.md
  commands/redmr.md
  commands/preship.md
  commands/draft.md
  commands/draftmr.md
  commands/revise.md
  skills/core-draft-mr/SKILL.md
)

# The files that call the command. FILES less those with no lookup of their own:
# agents/plan-improver.md gets the tree in its dispatch prompt, and
# commands/draftmr.md leaves the lookup to its skill.
CALLERS=()
for f in "${FILES[@]}"; do
  case "$f" in agents/plan-improver.md|commands/draftmr.md) ;; *) CALLERS+=("$f") ;; esac
done
unset f

# _scan <root> <file>...: one `<file>:<line>: <pattern>` per hit, by line and by each
# pair of adjacent lines joined by a space, since the text wraps. "file in the
# project source repo" (the commit rule) and "not the project source repo" (where
# the records live) are no tree lookup and are removed before matching.
_scan() {
  python3 - "$@" <<'PY'
import re, sys
root, files = sys.argv[1], sys.argv[2:]
PATTERNS = {
    "source_dir": r"source_dir",
    "source-repo": r"project source repo",
    "from-state": r"(baseline_sha|branch).*(from state|state/<project>\.toml|state file)",
    "state-from": r"(from state|state/<project>\.toml|state file).*(baseline_sha|branch)",
    "state-lacks": r"[Ss]tate lacks",
    "pending": r"pending_comments_file.*(from state|in state|per-project state|state/<project>\.toml)",
}
def clean(s):
    return s.replace("not the project source repo", "")
for f in files:
    lines = open(root + "/" + f, encoding="utf-8").read().split("\n")
    for i, line in enumerate(lines):
        pair = line + " " + lines[i + 1].strip() if i + 1 < len(lines) else line
        for name, pat in PATTERNS.items():
            if re.search(pat, clean(line)) or (
                re.search(pat, clean(pair)) and not re.search(pat, clean(lines[i + 1]))
            ):
                print(f"{f}:{i + 1}: {name}")
PY
}

# _region <file> <start fixed string> <end fixed string>: the lines from the first
# start match up to (not including) the next end match, flattened.
_region() {
  awk -v s="$2" -v e="$3" '!on && index($0, s) { on = 1; print; next }
    on && index($0, e) { exit } on { print }' "$ROOT/$1" | _flat
}

@test "#751 no step text names source_dir or the state file as the place to read" {
  local hits
  hits="$(_scan "$ROOT" "${FILES[@]}")"
  [ -z "$hits" ] || { echo "$hits" >&2; return 1; }
}

@test "#751 the patterns catch the old lines and pass the diff placeholder" {
  local d="$BATS_TEST_TMPDIR" i=0 l hits old=()
  while IFS= read -r l; do
    i=$((i + 1))
    printf '%s\n' "$l" > "$d/old$i.md"
    old+=("old$i.md")
  done <<'EOF'
   `baseline_sha` from `~/.claude/devagent/state/<project>.toml` and
   `source_dir` from config, then:
   git -C "$source_dir" rev-list HEAD "^$baseline_sha" 2>/dev/null
2. Verify branch step has completed (state file's `branch` field is
2. Verify state file has a `baseline_sha` (needed to diff actual
- State lacks `baseline_sha`/`branch` (preship cannot identify the push
4. Get the code under attack: `branch` and `baseline_sha` from state, then work
   the literal diff spec `<baseline_sha>..HEAD` in the project's `source_dir`.
   only: the project name, the project source repo directory, the output
5. Verify the plan's claims against the project source repo at HEAD — read the
   `pending_comments_file` is set in state, that file's path as a
7. Clear `pending_comments_file` from state after the plan is
EOF
  [ "$i" -eq 12 ]
  hits="$(_scan "$d" "${old[@]}")"
  for l in "${old[@]}"; do
    [[ "$hits" == *"$l:1: "* ]] || { echo "not caught: $(cat "$d/$l")" >&2; return 1; }
  done
  # Wrapped between the two words: only the pair window sees it.
  printf '%s\n' "2. Verify branch step has completed (state" "   file's \`branch\` field is set)" > "$d/wrap.md"
  [ -n "$(_scan "$d" wrap.md)" ]
  printf '%s\n' 'the diff spec `<baseline_sha>..HEAD`' '`<baseline_sha>..<SHA>`, literally' \
    "= \`baseline_sha..HEAD\` on the issue's branch" \
    'live in the devdoc, not the project source' 'repo' > "$d/new.md"
  l="$(_scan "$d" new.md)"
  [ -z "$l" ] || { echo "false hit: $l" >&2; return 1; }
}

# The files that name baseline_sha and are not swept, with the reason.
NOT_SWEPT=(
  commands/branch.md commands/commit.md commands/mergemr.md skills/next/SKILL.md   # a script runs the step
  agents/branch-reviewer.md agents/preship-verifier.md agents/redteam-reviewer.md  # the value is in the dispatch prompt
)

@test "#751 every step text that names baseline_sha is swept" {
  local got want
  got="$(cd "$ROOT" && grep -lF baseline_sha commands/*.md skills/*/SKILL.md agents/*.md \
    | grep -vxF -f <(printf '%s\n' "${FILES[@]}") | sort)"
  want="$(printf '%s\n' "${NOT_SWEPT[@]}" | sort)"
  [ "$got" = "$want" ] || { diff <(echo "$want") <(echo "$got") >&2; return 1; }
}

# _bad_calls <root> <file>...: every issue-context.sh that is not followed by both
# arguments.
_bad_calls() {
  local root="$1" f; shift
  for f in "$@"; do
    _flat < "$root/$f" | grep -oE 'issue-context\.sh.{0,24}' \
      | grep -vE '^issue-context\.sh"? <project> <Issue-N>' | sed "s|^|$f: |" || true
  done
}

@test "#751 every call names the project and the issue" {
  local bad
  bad="$(_bad_calls "$ROOT" "${CALLERS[@]}")"
  [ -z "$bad" ] || { echo "$bad" >&2; return 1; }
  printf '%s\n' 'Run `bash "x/issue-context.sh" <project>` first.' > "$BATS_TEST_TMPDIR/bad.md"
  [ -n "$(_bad_calls "$BATS_TEST_TMPDIR" bad.md)" ]
}

@test "#751 the callers are exactly these" {
  local got want
  got="$(cd "$ROOT" && grep -rl 'issue-context\.sh' commands skills agents docs --include='*.md' \
    | grep -vE '^docs/(specs|plans)/' | sort)"
  want="$(printf '%s\n' "${CALLERS[@]}" | sort)"
  [ "$got" = "$want" ] || { diff <(echo "$want") <(echo "$got") >&2; return 1; }
}

@test "#751 each dispatch contract and checker skill says what it does when the call fails" {
  local r
  r="$(_region docs/checking-dispatch-contract.md '3. **Package inputs as paths' '4. **Mandatory artifact header')"
  _in "checking contract, rung 3" "$r" "$CALL" "the issue's tree" 'exits non-zero' \
    '`baseline_sha=` is empty' 'dispatch nothing' 'stop the step'
  r="$(_region docs/draft-dispatch-contract.md '2. **Package intent to disk' '3. **Question-return protocol')"
  _in "draft contract, rule 2" "$r" "$CALL" "the issue's tree" '`pending_comments_file=`' \
    'exits non-zero' 'do not dispatch'
  r="$(_region skills/core-redmr/SKILL.md '4. Get the code under attack' '5. **A re-check.**')"
  _in "core-redmr, item 4" "$r" "$CALL" 'git -C "<tree>"' '<baseline_sha>..HEAD' 'exits non-zero' \
    '`baseline_sha=` is empty' 'halt and report'
  r="$(_region skills/core-preship/SKILL.md '4. Get the push content' '5. Write nothing')"
  _in "core-preship, item 4" "$r" "$CALL" 'git -C "<tree>"' '<baseline_sha>..<SHA>' 'exits non-zero' \
    '`baseline_sha=` is empty' 'halt and report' '40-hex head the invoking session pinned'
  r="$(_region skills/core-improve/SKILL.md "5. Verify the plan's claims" '6. Write nothing')"
  _in "core-improve, item 5" "$r" "$CALL" '`tree=`' 'exits non-zero' 'halt and report'
}

@test "#751 quality's gate uses the call's values and never skips on a failure" {
  local r halt
  r="$(_region commands/quality.md '4. **Uncommitted changes' '5. Invoke the `simplify` skill')"
  _in "quality, item 4" "$r" 'redraft.sh" <project> <issue> --tree' "$CALL" \
    'branch --show-current' 'git -C "<dir>" rev-list HEAD "^<baseline_sha>"' \
    'git -C "<dir>" status --porcelain' 'An empty `branch=` or `baseline_sha=` is a Stop' 'never a zero diff'
  [[ "$r" != *'2>/dev/null'* ]] || { echo "the gate hides git's error" >&2; return 1; }
  [[ "${r%%rev-list HEAD*}" == *'--tree'*'issue-context.sh'* ]] \
    || { echo "the calls must come in order, before rev-list" >&2; return 1; }
  halt="$(_region commands/quality.md '## Halt and ask if' '## Skipping policy')"
  _in "quality, halt list" "$halt" 'the issue has no recorded branch or baseline, or its tree is on another branch' \
    'run `/devagent:branch`'
  _in "quality, item 5" "$(_region commands/quality.md '5. Invoke the `simplify` skill' '6. Read the resolved')" '`<baseline_sha>..HEAD` in `<dir>`'
  _in "quality, commit" "$(_region commands/quality.md '## Commit your fixes' '## Completion handoff')" "in item 4's \`<dir>\`"
}

@test "#751 implement and document halt on the call's failure" {
  local r na="A prerequisite whose producing step is absent from the issue's checklist is N/A, not a halt"
  r="$(_region commands/implement.md '2. Verify the branch step' '3. Verify `imPlan.md` has')"
  _in "implement, item 2" "$r" "$CALL" 'A non-zero exit is a Stop' 'with or without a branch row' \
    'git -C "<tree>" branch --show-current' 'UNLESS' "$na"
  r="$(_region commands/document.md '2. Verify the issue has a baseline' '3. **Oneshot verify beat')"
  _in "document, item 2" "$r" "$CALL" 'non-zero exit or an empty `baseline_sha=` line is a Stop' 'UNLESS' "$na"
  r="$(_region commands/document.md '## Halt and ask if' '- Stop: imPlan.md lacks')"
  _in "document, halt entry" "$r" "- Stop: item 2's call exits non-zero or prints no baseline" 'branch step (8) is present'
  r="$(_region skills/core-document-actual-work/SKILL.md '1. The tree is `<dir>`' '2. A commit that matches no task')"
  _in "core-document, item 2" "$r" 'redraft.sh" <project> <issue> --tree' "$CALL" '`baseline_sha=` line'
}

@test "#751 review, redmr and preship stop when the call fails" {
  local f r
  for f in review redmr preship; do
    r="$(_region "commands/$f.md" '## Halt and ask if' '## Skipping policy')"
    _in "$f, halt list" "$r" 'issue-context.sh <project> <Issue-N>` exits non-zero'
    _in "$f, halt list" "$r" 'empty' 'run `/devagent:branch`'
    [ "$f" = preship ] || _in "$f, halt list" "$r" '`baseline_sha=`'
  done
  r="$(_region commands/review.md '2. Verify mr.md exists' '3. Resolve coding_standards')"
  _in "review, item 2" "$r" "$CALL" '`branch=`' '`baseline_sha=`' '`tree=`'
  r="$(_region commands/review.md '4a. **The re-check' '5. Save the review output')"
  _in "review, item 4a" "$r" "item 2's \`tree=\` directory"
  r="$(_region commands/review.md '6. **Commit applied fixes' '6a. **Re-stamp')"
  _in "review, item 6" "$r" "in item 2's \`tree=\` directory"
  r="$(_region commands/redmr.md '7. **Commit applied fixes' '7a. **Re-stamp')"
  _in "redmr, item 7" "$r" 'in `<tree>`'
}

@test "#751 preship's zero-diff check takes the call's tree and baseline" {
  local r
  r="$(_region commands/preship.md '## Zero-diff (artifact-only) issues' '## Halt and ask if')"
  _in "preship, zero-diff" "$r" "$CALL" 'zero_diff_classify git "<tree>" "<branch>" "<baseline_sha>"' 'NEVER auto-skip'
  [[ "${r%%zero_diff_classify*}" == *'issue-context.sh'* ]]
}

@test "#751 draft reads and clears the issue's own comments" {
  local r
  r="$(_region commands/draft.md '3. **Check for pending review comments' '4. **Resolve the step-2 tier first**')"
  _in "draft, item 3" "$r" "$CALL" '`pending_comments_file=`' 'A non-zero exit is a Stop'
  r="$(_region commands/draft.md '7. Clear' '8. On completion')"
  _in "draft, item 7" "$r" 'redraft.sh" <project> <issue> --clear-comments' 'after the plan is written' 'A non-zero exit is a Stop'
}
