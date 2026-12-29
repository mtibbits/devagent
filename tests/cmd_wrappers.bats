#!/usr/bin/env bats

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

bats_require_minimum_version 1.5.0   # #526: run --separate-stderr for the offender-naming test

CMD_DIR="$BATS_TEST_DIRNAME/../commands"

# #1153: item 4 of commands/implement.md, whitespace-flattened (its sentences wrap).
_impl_item4() { awk '/^4\. Invoke/{f=1} /^5\. /{f=0} f' "$CMD_DIR/implement.md" | tr '\n' ' ' | tr -s ' '; }

# #526: classify skills by the user-invocable frontmatter marker with YAML-truth
# semantics, matching the pytest guard (test_frontmatter_yaml.py). Echoes the
# sorted DIRECTORY names (never `basename` — every skill is SKILL.md) of the
# user-invocable (NOT hidden) skills. A skill is HIDDEN iff, inside its frontmatter
# (between the first two `---`), `user-invocable:` has a value — trailing `#comment`
# and whitespace stripped — that is exactly one of PyYAML's bool casings
# {false,False,FALSE}. A space after the colon is required (YAML mapping rule), so
# body text, `user-invocable:false` (no space), and quoted/other-cased values all
# read as user-invocable, agreeing with yaml.safe_load. CR-tolerant (a `\r` on a
# CRLF file must not defeat the `---` anchor or leak into the value). Verified
# mawk-safe (`[ \t]`, no gawk-isms).
_user_invocable_skills() {
  local dir="${1:-$BATS_TEST_DIRNAME/../skills}" f name val
  local -a uinv=()
  for f in "$dir"/*/SKILL.md; do
    [ -e "$f" ] || continue
    name="$(basename "$(dirname "$f")")"
    val="$(awk '
      /^---[ \t\r]*$/ { c++; if (c >= 2) exit; next }
      c == 1 && /^user-invocable:[ \t]/ {
        sub(/\r$/, ""); sub(/^user-invocable:[ \t]*/, ""); sub(/[ \t]*#.*/, ""); sub(/[ \t]+$/, "")
        print; exit
      }
    ' "$f")"
    case "$val" in
      false|False|FALSE) ;;          # hidden — omit from the user-invocable set
      *) uinv+=("$name") ;;
    esac
  done
  [ ${#uinv[@]} -eq 0 ] && return 0
  printf '%s\n' "${uinv[@]}" | sort | tr '\n' ' ' | sed 's/ $//'
}

# #526: assert the user-invocable set equals the expected skills, NAMING the
# offenders on stderr (not a bare count) on mismatch. Run-able for the AC3 test.
# shellcheck disable=SC2120  # args ARE passed by the offender-naming @test; the
# count @test calls it argless via the ${1:-}/${2:-} defaults.
_check_user_invocable() {
  local dir="${1:-$BATS_TEST_DIRNAME/../skills}" expected="${2:-capture next ship}" got
  got="$(_user_invocable_skills "$dir")"
  if [ "$got" != "$expected" ]; then
    echo "user-invocable skills mismatch: got ($got), expected ($expected)" >&2
    return 1
  fi
}

@test "draft.md exists and is non-empty" {
  [ -f "$CMD_DIR/draft.md" ]
  [ -s "$CMD_DIR/draft.md" ]
}

@test "draft.md documents \$NOTE parsing per spec §6.1" {
  grep -qE '\$NOTE' "$CMD_DIR/draft.md"
  grep -qE 'project|issue' "$CMD_DIR/draft.md"
}

@test "draft.md references the wrapped skill (superpowers:writing-plans)" {
  grep -q 'superpowers:writing-plans' "$CMD_DIR/draft.md"
  grep -q 'Fallback (superpowers absent)' "$CMD_DIR/draft.md"
  grep -q 'recommended: claude plugin install superpowers@claude-plugins-official' "$CMD_DIR/draft.md"
}

@test "draft.md instructs the pothole-register read + Potholes considered section (#286)" {
  grep -q 'potholes' "$CMD_DIR/draft.md"
  grep -q '## Potholes considered' "$CMD_DIR/draft.md"
}

@test "draft.md instructs the model to append a checklist log entry" {
  grep -q 'checklist-log.sh' "$CMD_DIR/draft.md"
}

@test "scope.md exists, invokes core-scope, parses \$NOTE, logs" {
  F="$CMD_DIR/scope.md"
  [ -f "$F" ]
  grep -q 'core-scope' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "improve.md exists, invokes core-improve, parses \$NOTE, logs" {
  F="$CMD_DIR/improve.md"
  [ -f "$F" ]
  grep -q 'core-improve' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "prune.md exists, invokes core-prune, parses \$NOTE, logs" {
  F="$CMD_DIR/prune.md"
  [ -f "$F" ]
  grep -q 'core-prune' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "tighten.md exists, invokes core-tighten, parses \$NOTE, logs" {
  F="$CMD_DIR/tighten.md"
  [ -f "$F" ]
  grep -q 'core-tighten' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "implement.md exists, invokes superpowers:executing-plans, parses \$NOTE, logs" {
  F="$CMD_DIR/implement.md"
  [ -f "$F" ]
  grep -q 'superpowers:executing-plans' "$F"
  grep -q 'Fallback (superpowers absent)' "$F"
  grep -q 'recommended: claude plugin install superpowers@claude-plugins-official' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "quality.md exists, invokes simplify, references coding_standards.md, logs" {
  F="$CMD_DIR/quality.md"
  [ -f "$F" ]
  grep -q 'simplify' "$F"
  grep -q 'coding_standards' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "document.md exists, invokes core-document-actual-work, parses \$NOTE, logs" {
  F="$CMD_DIR/document.md"
  [ -f "$F" ]
  grep -q 'core-document-actual-work' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "draftmr.md exists, invokes core-draft-mr, parses \$NOTE, logs" {
  F="$CMD_DIR/draftmr.md"
  [ -f "$F" ]
  grep -q 'core-draft-mr' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "review.md exists, invokes superpowers:requesting-code-review, logs" {
  F="$CMD_DIR/review.md"
  [ -f "$F" ]
  grep -q 'superpowers:requesting-code-review' "$F"
  grep -q 'Fallback (superpowers absent)' "$F"
  grep -q 'recommended: claude plugin install superpowers@claude-plugins-official' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "redmr.md exists, invokes core-redmr, parses \$NOTE, logs" {
  F="$CMD_DIR/redmr.md"
  [ -f "$F" ]
  grep -q 'core-redmr' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "impact.md exists, invokes core-impact, parses \$NOTE, logs" {
  F="$CMD_DIR/impact.md"
  [ -f "$F" ]
  grep -q 'core-impact' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

@test "lessonslearned.md exists, invokes core-lessons-learned, parses \$NOTE, logs" {
  F="$CMD_DIR/lessonslearned.md"
  [ -f "$F" ]
  grep -q 'core-lessons-learned' "$F"
  grep -q '\$NOTE' "$F"
  grep -q 'checklist-log.sh' "$F"
}

# #114: the capture family must document a REAL env-derivation path, not a
# non-existent "Phase 1 config loader". #570: DEVAGENT_PROJECT's real source is
# the OPERATOR — deriving it from the global pointer filed drafts under the
# wrong project, so the pointer cite was removed rather than re-pinned here.
@test "capture skill documents the env-derivation sources, not a phantom loader (#114/#570)" {
  F="$BATS_TEST_DIRNAME/../skills/capture/SKILL.md"
  grep -q 'CLAUDE_PLUGIN_ROOT' "$F"            # DEVAGENT_PLUGIN_DIR source
  grep -q 'config\.toml' "$F"                  # DEVAGENT_DEVDOC_DIR source
  grep -q 'devdoc_dir' "$F"
  grep -qF 'You type it.' "$F"                 # DEVAGENT_PROJECT source (operator)
  run grep -q 'Phase 1' "$F"                   # the phantom loader claim is gone
  [ "$status" -eq 1 ]
}

@test "file.md names the real push_mr env gate the script reads (#114)" {
  F="$CMD_DIR/file.md"
  grep -q 'DEVAGENT_PERMISSION_PUSH_MR' "$F"
}

# #133: a prerequisite whose producing step is absent from the issue's checklist
# must be treated as N/A, not halted on (docs-only omits analyze → draftmr; research
# omits branch → document).
@test "draftmr.md treats absent analyze step as N/A, not a halt (#133)" {
  F="$CMD_DIR/draftmr.md"
  grep -q 'absent from the issue' "$F"
  grep -q 'N/A' "$F"
  grep -qi 'docs-only' "$F"
}

@test "document.md treats absent branch step as N/A, not a halt (#133)" {
  F="$CMD_DIR/document.md"
  grep -q 'absent from the issue' "$F"
  grep -q 'N/A' "$F"
  grep -qi 'research' "$F"
}

@test "core-draft-mr and core-document-actual-work mirror the N/A carve-out (#133)" {
  grep -q 'absent from the issue' "$BATS_TEST_DIRNAME/../skills/core-draft-mr/SKILL.md"
  grep -q 'absent from the issue' "$BATS_TEST_DIRNAME/../skills/core-document-actual-work/SKILL.md"
}

@test "preship.md points to the checking-dispatch contract + keeps its wrapper duties (#149/#458/#528)" {
  F="$CMD_DIR/preship.md"
  [ -s "$F" ]
  grep -q 'core-preship' "$F"
  grep -q 'checklist-stuck.sh' "$F"
  # #528 INVERTS #458. #458 made preship.md a FULL carrier of the dispatch
  # contract (tier resolution, the inherit/context: enumeration). #528 extracted
  # that shared text into docs/checking-dispatch-contract.md, so preship.md is
  # now a POINTER stub: it keeps its `## Dispatch contract` heading, names the
  # doc it points at, and carries only its per-step delta (here, the bound
  # agent's default stamp). The full-carrier tokens (the step-model.sh call, the
  # inherit / context: subagent|inline enumeration) live in the doc now, and
  # dispatch-contract.bats asserts the doc carries them + that this wrapper is
  # correctly classified as a pointer.
  grep -q '^## Dispatch contract' "$F"
  grep -qF 'checking-dispatch-contract.md' "$F"
  grep -qF 'agent-default (preship-verifier)' "$F"
}

@test "command count matches the documented totals (#149)" {
  # Derived count — a new command that forgets the README/marketplace sweep
  # fails here instead of drifting silently (the '53 commands' class).
  # #452: next/capture/ship live as user-invocable skills; the skill half is
  # derived from the user-invocable frontmatter marker (core-* are pinned
  # `user-invocable: false`), so an unmarked core skill fails here too.
  # #526: the split is derived by `_user_invocable_skills` — a FRONTMATTER-scoped,
  # YAML-truth classifier (value in {false,False,FALSE}) that agrees with the
  # pytest guard and NAMES offenders, not the old whole-file literal-lowercase
  # grep (which missed `user-invocable: False` and failed as a bare count).
  # #579: the totals are DERIVED from the tree, never literals here. #566 records
  # the old `-eq 58` literal hand-patched five times after silent drift: the
  # guard agreed with the docs only because both were edited together. Now a
  # new command reddens the DOCS (named below) and this file needs no edit.
  root="$CMD_DIR/.."
  n="$(ls "$CMD_DIR"/*.md | wc -l)"
  _check_user_invocable   # names offenders on stderr, fails on mismatch (AC3)
  s="$(_user_invocable_skills | wc -w)"
  total=$((n + s))
  [ "$n" -gt 0 ] && [ "$s" -gt 0 ]          # a broken glob must not derive "0"
  # One predicate-driven sweep DISCOVERS the homes (no enumerated list to lag
  # behind a new home, Issue-458): every "<N> slash commands" claim under the
  # public doc roots must carry the derived total. docs/plans is build history
  # and is deliberately outside the roots.
  roots=(README.md CHANGELOG.md changelog.d CONTRIBUTING.md SECURITY.md .claude-plugin
         docs-site docs/configuration.md docs/concurrency.md docs/specs commands skills templates)
  homes=0; stale=""
  while IFS= read -r hit; do
    homes=$((homes + 1))
    case "$hit" in
      *":${total} slash commands") ;;
      *) stale+="${hit}"$'\n' ;;
    esac
  done < <(cd "$root" && grep -rIoE '[0-9]+ slash commands' "${roots[@]}" 2>/dev/null)
  if [ -n "$stale" ]; then
    echo "stale slash-command total (tree derives ${total} = ${n} commands + ${s} skills):" >&2
    printf '%s' "$stale" >&2
    return 1
  fi
  # Floor: the homes known today (README x2 lines, CHANGELOG, both manifests,
  # spec). docs-site/index.md was a home until #998 retired it: the landing page
  # does not carry the count. The docs-site root stays in the sweep, so a page
  # that writes the phrase is enrolled automatically. A path typo that empties
  # the sweep would otherwise pass vacuously. changelog.d/ is a root (#1127): an
  # entry file is a home until a release moves it into CHANGELOG.md, and the
  # folder is absent after a release (grep's complaint is discarded). The floor
  # stays 6: it is a floor, and entry files can only add homes.
  [ "$homes" -ge 6 ]
  # Assert the SPLIT, not just the sum: a 4th command->skill conversion keeps
  # the sum and would slip through a sum-only check while falsifying README's
  # and the spec's explicit split claims (#452, #535 redmr).
  grep -qF "${total} slash commands (${n} commands + ${s} user-invocable" "$root/README.md"
  grep -qF "${n} + ${s} = the ${total} slash commands" "$root/docs/specs/2026-05-19-devagent-plugin-design.md"
  grep -qF "command-form slash command (${n})" "$root/docs/specs/2026-05-19-devagent-plugin-design.md"
}

@test "user-invocable: frontmatter 'user-invocable: False' is hidden (#526)" {
  # Co-locate a visible skill so the assertion proves the classifier DISTINGUISHES
  # hidden-False from visible, not merely returns empty (which an empty glob does too).
  mkdir -p "$BATS_TEST_TMPDIR/skills/core-x" "$BATS_TEST_TMPDIR/skills/vis0"
  cat > "$BATS_TEST_TMPDIR/skills/core-x/SKILL.md" <<'S'
---
name: core-x
user-invocable: False
---
body
S
  printf -- '---\nname: vis0\n---\nbody\n' > "$BATS_TEST_TMPDIR/skills/vis0/SKILL.md"
  run _user_invocable_skills "$BATS_TEST_TMPDIR/skills"
  [ "$status" -eq 0 ]
  [ "$output" = "vis0" ]   # capital-False → hidden; vis0 (no marker) → visible (matches pytest)
}

@test "user-invocable: inline-comment 'false  # c' is hidden (#526)" {
  mkdir -p "$BATS_TEST_TMPDIR/skills/core-y" "$BATS_TEST_TMPDIR/skills/vis0"
  cat > "$BATS_TEST_TMPDIR/skills/core-y/SKILL.md" <<'S'
---
name: core-y
user-invocable: false  # hidden from the menu
---
body
S
  printf -- '---\nname: vis0\n---\nbody\n' > "$BATS_TEST_TMPDIR/skills/vis0/SKILL.md"
  run _user_invocable_skills "$BATS_TEST_TMPDIR/skills"
  [ "$status" -eq 0 ]
  [ "$output" = "vis0" ]   # comment-form false → hidden; vis0 → visible
}

@test "user-invocable: CRLF frontmatter 'user-invocable: false' is hidden (#526)" {
  # A \r must not defeat the '---' anchor or leak into the value (yaml.safe_load
  # parses CRLF fine → HIDDEN; the classifier must agree).
  mkdir -p "$BATS_TEST_TMPDIR/skills/core-crlf" "$BATS_TEST_TMPDIR/skills/vis0"
  printf -- '---\r\nname: core-crlf\r\nuser-invocable: false\r\n---\r\nbody\r\n' \
    > "$BATS_TEST_TMPDIR/skills/core-crlf/SKILL.md"
  printf -- '---\nname: vis0\n---\nbody\n' > "$BATS_TEST_TMPDIR/skills/vis0/SKILL.md"
  run _user_invocable_skills "$BATS_TEST_TMPDIR/skills"
  [ "$status" -eq 0 ]
  [ "$output" = "vis0" ]   # core-crlf hidden despite CRLF; vis0 visible
}

@test "user-invocable: body-text marker outside frontmatter does not hide (#526)" {
  mkdir -p "$BATS_TEST_TMPDIR/skills/vis"
  cat > "$BATS_TEST_TMPDIR/skills/vis/SKILL.md" <<'S'
---
name: vis
argument-hint: "x"
---
This skill mentions `user-invocable: false` in its body prose.
S
  run _user_invocable_skills "$BATS_TEST_TMPDIR/skills"
  [ "$status" -eq 0 ]
  [ "$output" = "vis" ]   # frontmatter-scoped: body text neither satisfies nor trips it
}

@test "every wrapper INVOKING a superpowers skill pairs it with fallback twin + nudge (#541)" {
  # Review finding (#541 r1): derive from ANY `superpowers:` mention, not an
  # 'invoke…`superpowers:' phrasing regex — a differently-worded 4th wrapper
  # ("Use the `superpowers:x` skill…") must fail here, not walk past the pin.
  # Allowlist below is for NAME-DROP-ONLY command files (none today).
  local allowlist="" invokers count=0 f
  invokers=$(grep -rl 'superpowers:' "$CMD_DIR" --include='*.md')
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case " $allowlist " in *" $(basename "$f") "*) continue ;; esac
    grep -q 'Fallback (superpowers absent)' "$f"
    grep -q 'recommended: claude plugin install superpowers@claude-plugins-official' "$f"
    count=$((count + 1))
  done <<< "$invokers"
  [ "$count" -eq 3 ]   # draft, implement, review — the filter-then-count guard
}

@test "docs homes: no silent-degradation claim; recommended statement present (#541)" {
  local REPO_ROOT="$CMD_DIR/.."
  # POSTURE homes only (README, commands/, spec, docs-site/ — #461 — and the
  # reference documents that left it, docs/configuration.md and docs/concurrency.md, #997) —
  # deliberately NOT repo-wide:
  # evals/smoke/README.md:11 says "silently degrades" about subagent isolation,
  # unrelated and staying (improve finding: a repo-wide sweep can never go green).
  run grep -ril 'silently degrade' "$REPO_ROOT/README.md" "$CMD_DIR" "$REPO_ROOT/docs/specs" "$REPO_ROOT/docs-site" \
    "$REPO_ROOT/docs/configuration.md" "$REPO_ROOT/docs/concurrency.md"
  [ "$status" -eq 1 ]
  # delta-pinning tokens (Issue-318: born-green presence greps prove nothing):
  grep -qF 'Recommended — superpowers' "$REPO_ROOT/README.md"       # NEW heading token
  run grep -F 'Prerequisite — superpowers' "$REPO_ROOT/README.md"   # OLD token must be GONE
  [ "$status" -eq 1 ]
  grep -qF 'preferences, not requirements (#541)' "$REPO_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md"
}

@test "the three superpowers invocation lines match (#541 AC3; implement leg whitespace-flattened, #1153)" {
  grep -qF 'Otherwise invoke the `superpowers:writing-plans` skill.' "$CMD_DIR/draft.md"
  # #1153: implement's invocation now names the Tree and finish rules and wraps,
  # so it is matched whitespace-flattened inside item 4.
  grep -qF 'Invoke `superpowers:executing-plans` with `$ISSUE_DIR/imPlan.md` as the plan path, under the **Tree and finish rules** below' <<<"$(_impl_item4)"
  grep -qF 'Invoke `superpowers:requesting-code-review` with the diff scope' "$CMD_DIR/review.md"
}

@test "implement.md item 4 gives the tree and finish rules on every executing path (#1153)" {
  local x; x="$(_impl_item4)"
  [ "${#x}" -ge 400 ]   # the slice is item 4, not empty
  [ "$(grep -c 'Tree and finish rules (#1153)' "$CMD_DIR/implement.md")" -eq 1 ]
  grep -qF 'These rules hold on `superpowers:executing-plans`, on a switch to `superpowers:subagent-driven-development`, and on the no-draft direct path' <<<"$x"
  grep -qF "declared worktree preference" <<<"$x"
  grep -qF "Work in the issue's recorded tree." <<<"$x"
  grep -qF 'That tree is the `tree=` line of item 2'"'"'s call.' <<<"$x"   # #751: the script holds the rule
  grep -qF 'Do not create or enter any other worktree' <<<"$x"
  grep -qF 'no `EnterWorktree`, no `git worktree add`, no subagent dispatched with worktree isolation' <<<"$x"
  # born_red=true: the Completion handoff runs born-red.sh, which adds its own ephemeral worktree.
  grep -qF "devagent's own scripts are exempt, such as born-red.sh's ephemeral baseline tree" <<<"$x"
  grep -qF 'Do not run `superpowers:finishing-a-development-branch`.' <<<"$x"
  grep -qF 'Do not merge the issue branch, push it, delete it or open a PR from it' <<<"$x"
  grep -qF "continue with item 6 and this command's Completion handoff in the same turn" <<<"$x"
}

@test "implement.md's tree and finish rules scope branch-step claims and the one-shot carve-out by the checklist (#1153)" {
  # The no-draft direct path is the oneshot checklist: no branch, ship or mergemr row.
  local x; x="$(_impl_item4)"
  grep -qF 'When the active revision block has a branch step (8), it has already checked the issue branch out there' <<<"$x"
  grep -qF 'without one, work on the current tree as item 2 says' <<<"$x"
  grep -qF "devagent's ship and mergemr steps integrate it, where the checklist has them" <<<"$x"
  grep -qF "set through devagent's \`use_worktree\` and, where the checklist has one, the branch step" <<<"$x"
  # Without a branch step (the oneshot tier), a push, merge or PR the issue names is the work itself;
  # with one, the finish ban holds and ship/mergemr integrate the branch.
  grep -qF 'When the active revision block has no branch step (8), a push, merge or PR that the issue body names as the work is that work, not branch integration' <<<"$x"
  ! grep -qF '(a one-shot action) is that work' <<<"$x" || false
  ! grep -qF 'Do not merge, push, delete the branch or open a PR' <<<"$x" || false
  ! grep -qF 'The branch step has already checked the issue branch out there' <<<"$x" || false
}

@test "implement.md's #541 fallback paragraph is unchanged (#1153 AC4)" {
  _fb() { sed -n '/Fallback (superpowers absent)/,/recommended: claude plugin install/p' "$1"; }
  local want; want="$(cat <<'EOF'
   **Fallback (superpowers absent):** if that Skill invocation errors
   (`Unknown skill: superpowers:executing-plans`, #541), execute
   `$ISSUE_DIR/imPlan.md` directly: task-by-task in plan order, running
   each task's stated test/verify steps before moving on, one signed-off
   commit per task (`git commit -s` — the same granularity the wrapped
   skill defaults to); items 5–6 of this command apply unchanged. Print
   the nudge line verbatim and continue:
   `recommended: claude plugin install superpowers@claude-plugins-official`
EOF
)"
  [ "$(_fb "$CMD_DIR/implement.md" | wc -l)" -eq 8 ]
  [ "$(_fb "$CMD_DIR/implement.md")" = "$want" ]
  sed 's/one signed-off/two signed-off/' "$CMD_DIR/implement.md" > "$BATS_TEST_TMPDIR/impl.md"
  [ "$(_fb "$BATS_TEST_TMPDIR/impl.md")" != "$want" ]   # planted control
}

@test "user-invocable check names the offending skill, not a bare count (#526)" {
  mkdir -p "$BATS_TEST_TMPDIR/skills/core-oops"
  cat > "$BATS_TEST_TMPDIR/skills/core-oops/SKILL.md" <<'S'
---
name: core-oops
description: a core skill that forgot the marker
---
body
S
  run --separate-stderr _check_user_invocable "$BATS_TEST_TMPDIR/skills" "capture next ship"
  [ "$status" -eq 1 ]
  # shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
  [[ "$stderr" == *core-oops* ]]
}

@test "lessonslearned.md/cleanup.md describe the layered drain, not the by-hand landing (#611)" {
  grep -qF -- '--layer' "$CMD_DIR/lessonslearned.md"
  grep -qF 'commit_devdoc' "$CMD_DIR/cleanup.md"
  for f in lessonslearned cleanup; do run grep -n 'every project but devagent' "$CMD_DIR/$f.md"; [ "$status" -eq 1 ]; done
  grep -qi 'once per layer' "$CMD_DIR/draft.md"
}

@test "#944 the branch and cleanup docs and the changelog state the recorded-worktree rules" {
  . "$BATS_TEST_DIRNAME/lib/changelog-text.bash"
  . "$BATS_TEST_DIRNAME/lib/rounds-docs.bash"
  local br cl all log
  br="$(_flat "$CMD_DIR/branch.md")"
  cl="$(_flat "$CMD_DIR/cleanup.md")"
  all="$(changelog_text "$BATS_TEST_DIRNAME/..")"
  log="$(_cl_entry '(#944).**' <<<"$all")"
  # The five places where the rule departs from the issue's wording (operator, 2026-12-22).
  local -a rules=(
    "that is \`source_dir\` itself counts as not recorded"
    "a separate clone counts when"
    "the expected branch is the recorded one"
    "a detached worktree with a recorded branch is refused"
    "only remedies that work in the state found")
  _in branch.md "$br" "${rules[@]}" 'It never falls back to `HEAD`'
  _in "the #944 changelog entries" "$(_flat <<<"$log")" "${rules[@]}"
  _in cleanup.md "$cl" "${rules[0]}" \
    'source tree not restored (recorded worktree <path>); devdoc commit and state GC follow'
  [ "$(grep -c '^- \*\*Changed (breaking): ' <<<"$log")" -eq 1 ]
  [ "$(grep -c '^- \*\*Changed: ' <<<"$log")" -eq 1 ]
  [[ "$br" != *"keep today's behaviour on a re-run (#944)"* ]]
}

@test "core-draft-mr halts on a failed-scan shellcheck artifact only under the shellcheck family (#692)" {
  . "$BATS_TEST_DIRNAME/lib/rounds-docs.bash"
  local sk="$BATS_TEST_DIRNAME/../skills/core-draft-mr/SKILL.md" f halt body
  local -a rule=('the newest shellcheck artifact is not a completed scan'
    'never take counts from an earlier-dated artifact'
    'Under any other known family, quote no shellcheck counts and do not halt')
  # The body that has to state the rule beside the halt entry: the Workflow section of the
  # command, the Testing step of the skill.
  for f in "$CMD_DIR/draftmr.md" "$sk"; do
    halt="$(_section "$f" '## Halt and ask if' | _flat)"
    if [ "$f" = "$sk" ]; then
      body="$(awk '/^4[.] [*][*]Fill Testing section/{f=1} /^5[.] /{f=0} f' "$f" | _flat)"
    else
      body="$(_section "$f" '## Workflow' | _flat)"
    fi
    _in "$f: the halt entries" "$halt" "${rule[@]}"
    _in "$f: the step text" "$body" "${rule[@]}"
  done
  # The skill points at the command for the rule itself.
  _in draftmr.md "$(_section "$CMD_DIR/draftmr.md" '## Workflow' | _flat)" \
    'a value that is no known family, or that cannot be read, counts as `shellcheck` here' \
    'A later line that starts `shellcheck: aborted (` means it did not complete'
}

@test "analyze.md says what an interrupted run and an unreadable analyze key leave behind (#692)" {
  local t; t="$(tr -s '[:space:]' ' ' < "$CMD_DIR/analyze.md")"
  [[ "$t" == *'An interrupt that also stops `analyze.sh` (Ctrl-C) leaves the row as it was'* ]]
  [[ "$t" == *'a SIGKILL leaves no marker line'* ]]
  [[ "$t" == *'An `analyze` key that is set and cannot be read'* ]]
}
