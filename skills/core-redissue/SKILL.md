---
name: core-redissue
description: Adversarially review a capture draft using the resolved redteam_issue template (§12 registry); write findings to redteam.md. Triggers when /devagent:redissue is invoked.
user-invocable: false
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
---

# devagent-redissue

## Inputs

- `draft_path` — absolute path to `Captures/<slug>/draft.md`.
- `redteam_prompt` — the resolved red-team prompt, passed by the command (#443:
  either a monolithic `redteam_issue` override that shadows all tiers, or the
  composed `redteam_issue_shared` + the cumulative tier parts for the triage tier —
  Light/Standard/Full — per the §12 registry: project paths → devdoc override →
  plugin default). Either way it is the complete prompt for the chosen tier.
- `tiers_path` — optional; absolute path to `Captures/<slug>/tiers.toml`, the
  draft's model-tier proposal (#1101).

## Procedure

1. Before you read the draft, record which text this review is of. Run it
   exactly as written, with nothing set in front of it:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/stamp-review.sh" --begin "<draft_path>"
   ```

   If it fails, stop: report its message and write no review.
2. Read the draft.
3. Apply each check in the red-team prompt verbatim. Do not skip
   sections because they "seem fine". Format precedence (#134): the
   template defines the checks; THIS skill defines the output —
   severity taxonomy, summary counts, and verdict vocabulary, nothing
   else. If a resolved template (including a project override)
   specifies a different output format, this skill's output contract wins.
4. With `tiers_path`, review the proposal as part of the draft, at the usual
   severities: each token is legal (`model_token_allowlist`) and not
   `inherit`, and each reason is grounded in the draft's scope and checks.
5. Group findings by severity:
   - **Blocking** — must be addressed before filing.
   - **Recommended** — should be addressed; not a hard stop.
   - **Nits** — wording, formatting, micro-improvements.
6. End with `Verdict: ship | revise | split`.
   - `ship` — zero blocking findings; recommended/nits acceptable
   - `revise` — one or more blocking findings, single issue still viable
   - `split` — capture is structurally multiple issues

## Output

Write to `<devdoc>/Captures/<slug>/redteam.md` in this shape —
ADDITIONALLY including the resolved template's check structure verbatim
(review-tier line, 16-dimension scorecard with per-dimension scores and
Clean/N-A caption, adversarial questions, and the Required Changes /
Suggested Improvements sections): those are adopted output, not
competing format. The file has exactly one `### Blocking (N)` heading, with N
the plain number of blocking findings: the leak gate reads the count there,
and refuses to file a capture whose record it cannot read.

```markdown
# Red-team — <slug>

Run: <YYYY-MM-DD HH:MM>

### Blocking (N)
- <finding>

### Recommended (N)
- <finding>

### Nits (N)
- <finding>

Verdict: ship | revise | split
```

After the file is written, stamp it. The script adds the `Reviewed-sha256:`
line, which ties the review to the text you read; never write that line
yourself:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/stamp-review.sh" --end "<draft_path>"
```

If it refuses, the review is not stamped and the capture cannot be filed.
When the message is about the `### Blocking (N)` heading, correct the heading
and run the `--end` line again. For any other refusal, report its message and
run the review again from step 1.

## Anti-patterns

- Do not edit `draft.md` or `tiers.toml`. The operator owns the draft.
- Do not invent acceptance criteria not present in the draft just to
  give yourself something to find.
- Do not write `Verdict: ship` if any Blocking finding exists.

## Verification

Verified via fixture-grep against SKILL.md contract structure.
