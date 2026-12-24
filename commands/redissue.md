---
description: Run the issue red-team prompt against a capture draft; write redteam.md
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "<capture-slug>"
---

# /devagent:redissue

Args: `<capture-slug>`

## Behavior

1. Locate `<devdoc>/Captures/<slug>/draft.md`. Abort if missing. Also note
   `Captures/<slug>/tiers.toml` when present (the draft's model-tier proposal).
   If an issue draft (not an epic) has none and its body was written outside
   the capture run, run the capture skill's **Propose model tiers** step first.
2. Resolve the red-team prompt (#443 — tier-split, loaded per the triage gate):
   - **Monolith override first.** Resolve `redteam_issue` via the artifact order
     (project paths → devdoc templates → plugin templates). The plugin ships NO
     monolith, so this resolves ONLY when a project/devdoc override exists; if it
     does, that single file is the WHOLE prompt and **shadows all tiers**
     (backward compat) — pass it as-is and skip the tier composition.
   - **Else compose from tiers.** Resolve + read `redteam_issue_shared` (it carries
     the triage gate, severity scale, adversarial questions, and output contract).
     Decide the review tier from its triage gate, then read the CUMULATIVE tier
     parts: Light → `redteam_issue_light`; Standard → `+redteam_issue_standard`;
     Full → `+redteam_issue_full`. Each dimension lives in exactly one part; a
     Light run never loads the Standard/Full dimension bodies (the token saving).
3. Invoke the **core-redissue** skill with `draft_path` (and `tiers_path` when
   `tiers.toml` exists) and the resolved prompt
   (the whole monolith override, or shared + the selected cumulative tier parts).
4. The skill writes findings to `<devdoc>/Captures/<slug>/redteam.md`
   structured with `### Blocking`, `### Recommended`, `### Nits`,
   and a one-line `Verdict: ship | revise | split` footer.
   The skill also stamps the file with the hash of the text it reviewed, by
   running `stamp-review.sh` before it reads the draft and again after it
   writes `redteam.md`. `/devagent:file` refuses a capture whose review is
   missing, unstamped or older than its draft, so any later edit to `draft.md`
   (other than the epic's URL on the `Parent epic:` line) needs a new run.
5. Report the path and verdict, and any refusal of the stamp script. Do NOT modify `draft.md` or `tiers.toml` —
   the operator decides whether to revise based on the findings.

## Env contract

Same as `/devagent:capture`.
