#!/usr/bin/env bats
# SIBLING: tests/prompt-size-canary.bats (#531) guards the other per-invocation
# prompt files (agents/*.md, checking-command wrappers, capture/ship skills) on
# this SAME frontmatter-stripped-body measure. This file keeps next.md's own
# tight 3,057/800 pins (its proven-doubler history earns them); do not merge.
#
# #439 size canary: next.md doubled in three weeks (2,961 → 5,659 chars,
# 06-18 → 07-10) before the thinning; the operative body of its successor
# (skills/next/SKILL.md) reloads on ~14 steps per --auto traversal, so silent
# regrowth is a per-issue token tax. Ceiling per #439's target, raised once by #782:
# its no-polling rule (CI PENDING/UNKNOWN is information; never re-run next or gh to
# wait for CI) must load on EVERY invocation, so it lives here, not in a reference.
# Measured body after #782: 2151 chars; ceiling = 2151 + 25 = 2176. #885 added the
# mergemr WAITING line to that rule inside the same ceiling: body now 2170 chars.
# #1138 shortened the body to 2136 chars and kept the ceiling. #962 added the
# operator-question line (an ASK: block is an instruction; operator-question is
# a stop that never follows CHAIN:), which must also load on every invocation:
# measured body after #962 = 2540 chars (+404); ceiling = 2176 + 404 = 2580.
# #1244 added one sentence to that line (UNFINISHED ANSWER: and UNREADABLE
# QUESTION: are stops too, and the session never runs the printed Finish: line),
# which must load on every invocation for the same reason: measured body after
# #1244 = 2669 chars (+129); ceiling = 2580 + 129 = 2709.
# #1169 added the efficiency-due relay line (an efficiency review due for … line is
# information; repeat it word for word, run nothing; an efficiency warning after the close
# never re-runs cleanup), which must load on every invocation: measured body before
# #1169 = 2700 chars, after = 2914 (+214); ceiling = 2709 + 214 = 2923.
# #1331 added the tracker-comment line (comments go through scripts/post.sh and are
# never asked about first), which must load on every invocation, since a comment can be
# due in any step: measured body before #1331 = 2917 chars, after = 3051 (+134);
# ceiling = 2923 + 134 = 3057.
# The floor is an ANTI-VACUOUS guard, not a contract guard: it catches a
# missing/emptied file (0 chars would otherwise satisfy the ceiling), but at a
# 3051-char body it only fires once ~70% of the text is gone. The contracts themselves are pinned by the
# #125/#116 literal greps in tests/command-usage-docs.bats.

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

REPO="${BATS_TEST_DIRNAME}/.."
SKILL="$REPO/skills/next/SKILL.md"

@test "skills/next/SKILL.md exists (#439 canary is not vacuous)" {
  [ -f "$SKILL" ]
}

@test "operative body (frontmatter-stripped) is 800..3057 chars (#439, #782, #962, #1244, #1169, #1331)" {
  # Body-side complement of the frontmatter extractor idiom in
  # tests/lib/skill-fixture-check.sh (`next` skips the --- delimiters).
  body_chars="$(awk '/^---$/{c++; next} c>=2{print}' "$SKILL" | wc -c)"
  echo "body_chars=$body_chars" >&2
  [ "$body_chars" -le 3057 ]
  [ "$body_chars" -ge 800 ]
}

@test "skills/next tells the caller to give next.sh the longest Bash timeout (#1064)" {
  # An --auto chain runs ship and mergetoall in-process and never loads their pages.
  sed -n '/^## Run the script/,$p' "$SKILL" | tr '\n' ' ' | grep -qF 'longest Bash tool timeout (600000 ms)'
}
