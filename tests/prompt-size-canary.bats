#!/usr/bin/env bats
# #531 size canary for the PER-INVOCATION prompt files — the agent definitions
# (agents/*.md), the checking-command wrappers (commands/{preship,redmr,improve}),
# and the converted user-facing skills (skills/{capture,ship}). Sibling of
# tests/skill-next-size-canary.bats, which guards skills/next/SKILL.md on the SAME
# frontmatter-stripped-body measure — that canary's 3,057/800 pins (#1331) are NOT touched
# here (they carry next.md's proven-doubler history; see that file).
#
# Measure: frontmatter-stripped body chars, the EXACT next-canary idiom
#   awk '/^---$/{c++; next} c>=2{print}' | wc -c
# (the `;next` matters — without it the closing `---` falls through and every
# count is +4; #439 "state the basis, subtract like from like").
#
# Ceilings ≈ current + ~25% headroom; floors ≈ half of current (anti-hollowing).
# The headroom is deliberately LOOSER than the next canary's tight ~1-2% (2176 on
# a 2151 body, #782; 2580 on 2540, #962; 2709 on 2669, #1244; 2923 on 2914, #1169; 3057 on 3051, #1331): next.md is the proven-doubler with a
# known regrowth driver, so it earns a tight pin; these are stabler prompt bodies where a ~25% ceiling still
# catches doubling without flapping on ordinary edits. Numbers documented per
# file below (measured at baseline 090d1a5; tests-only, so identical at HEAD).
#
#   file                          body   floor  ceiling
#   agents/preship-verifier.md   15445   7720  19450   (re-pinned by #1241: delta mode with its rendered example, the mode line, the tests-only form and the full-run example's run block; 12,457 before; floor 50 %, ceiling 126 %)
#   agents/redteam-reviewer.md    8291   4150  10450   (re-pinned by #930: the [UNCLASSIFIED] tag, ## Chain analysis and the ## Re-check brief with its example; 5,407 before; floor 50 %, ceiling 126 %)
#   agents/plan-improver.md      12025   6000  15150   (re-pinned by #1358: the match rule, the third register line form and the no-agent path; 10,054 before; floor 50 %, ceiling 126 %)
#   agents/branch-reviewer.md     2265   1130   2860   (re-pinned by #930: the ## Re-check brief and its ledger example; 1,013 at #1222; floor 50 %, ceiling 126 %)
#   agents/plan-drafter.md         753    250    830   (#1221: a pointer body; the ceiling keeps it one; 541 until redmr; re-pinned by #1265: one standing rule)
#   agents/pothole-matcher.md   2116   1050   2650   (added by #1358; floor 50 %, ceiling 126 %)
#   commands/preship.md          19065   7600  19100   (#1241 added steps 2d and 5b, #1062 the record check, #884 the issue in its helper calls, and all kept the ceiling: 35 chars are left, so the next addition thins or re-pins; the pin is from 15,185, re-pinned by #1098: the shared bare-number LEAD on top of #1287's preship verdict record; 11,763 at #1122; floor 50 %, ceiling 126 %)
#   commands/review.md           14410   7200  18200   (added by #930: the pointer to docs/fix-recheck-rounds.md, its deltas, the re-check dispatch and 5a's lint; 11,879 before; floor 50 %, ceiling 126 %)
#   commands/redmr.md            12374   6200  15600   (re-pinned by #930: the pointer to docs/fix-recheck-rounds.md, its deltas and 7b's red-run round, on top of #1265's item 7b; 9,133 before; floor 50 %, ceiling 126 %)
#   commands/improve.md          15257   7600  19200   (re-pinned by #929: the fix-and-recheck loop, its two questions, the answers and the per-exit handoff replace the two halts; pointers to spec §5.2 and operator-questions.md carry the mechanics; 8,368 before; floor 50 %, ceiling 126 %)
#   skills/capture/SKILL.md       4453   2100   5400   (re-pinned by #1101: Propose model tiers)
#   skills/ship/SKILL.md          3389   1700   4300   (re-pinned by #1098: the bare-number sentence; 2,981 before; floor 50 %, ceiling 126 %)

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

REPO="${BATS_TEST_DIRNAME}/.."

# file:floor:ceiling — the curated per-invocation list. agents/ entries are also
# completeness-guarded below (a NEW agent must join this list); commands/ and
# skills/ entries are curated (only the heavy per-invocation files qualify — most
# commands are thin, most skills are not per-invocation prompts).
_ROWS=(
  "agents/preship-verifier.md:7720:19450"
  "agents/redteam-reviewer.md:4150:10450"
  "agents/plan-improver.md:6000:15150"
  "agents/branch-reviewer.md:1130:2860"
  "agents/plan-drafter.md:250:830"
  "agents/pothole-matcher.md:1050:2650"
  "commands/preship.md:7600:19100"
  "commands/review.md:7200:18200"
  "commands/redmr.md:6200:15600"
  "commands/improve.md:7600:19200"
  "skills/capture/SKILL.md:2100:5400"
  "skills/ship/SKILL.md:1700:4300"
)

_body_chars() { awk '/^---$/{c++; next} c>=2{print}' "$1" | wc -c; }

@test "every guarded per-invocation file exists (anti-vacuous, #439)" {
  for row in "${_ROWS[@]}"; do
    local f="${row%%:*}"
    [ -f "$REPO/$f" ] || { echo "missing guarded file: $f" >&2; return 1; }
  done
}

@test "each per-invocation body is within [floor, ceiling] chars (#531)" {
  local fail=0
  for row in "${_ROWS[@]}"; do
    local f="${row%%:*}"; local rest="${row#*:}"
    local floor="${rest%%:*}"; local ceiling="${rest#*:}"
    local n; n="$(_body_chars "$REPO/$f")"
    if [ "$n" -lt "$floor" ]; then
      echo "FLOOR: $f body=$n < $floor (hollowed out — did a section get lost?)" >&2; fail=1
    fi
    if [ "$n" -gt "$ceiling" ]; then
      echo "CEILING: $f body=$n > $ceiling (regrowth — thin it or raise the pin deliberately)" >&2; fail=1
    fi
  done
  [ "$fail" -eq 0 ]
}

@test "agents/*.md completeness: every agent is size-guarded (a NEW agent REDs, #439)" {
  # The enumerable subset: EVERY agents/*.md is a per-invocation prompt by
  # definition, so the list must cover all of them. A 4th agent that lands
  # without a row reds here — closing the silent-add hole (#448/#449/#450 class).
  local guarded=""
  for row in "${_ROWS[@]}"; do
    case "${row%%:*}" in agents/*) guarded="$guarded ${row%%:*}";; esac
  done
  local n_guarded; n_guarded="$(echo $guarded | wc -w)"
  local n_actual; n_actual="$(find "$REPO/agents" -maxdepth 1 -name '*.md' | wc -l)"
  [ "$n_actual" -eq "$n_guarded" ] || {
    echo "agents/*.md count=$n_actual but $n_guarded are size-guarded — add the new agent to _ROWS" >&2
    find "$REPO/agents" -maxdepth 1 -name '*.md' -printf '  %f\n' >&2; return 1; }
  local rel
  for a in "$REPO"/agents/*.md; do
    rel="agents/$(basename "$a")"
    [[ " $guarded " == *" $rel "* ]] || { echo "unguarded agent: $rel" >&2; return 1; }
  done
}
