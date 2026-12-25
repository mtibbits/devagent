---
name: core-preship
description: "Step 17: verify in fresh context that the committed branch meets the issue's acceptance criteria and contains every blocking finding before ship"
when_to_use: After /devagent:redmr and before /devagent:ship. Run as part of /devagent:preship.
user-invocable: false
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
context: fork
agent: devagent:preship-verifier
---

# devagent-preship

Step 17 of the devAgent 25-step workflow (file-ordered between redmr and ship;
the number is unique, not sequential — file order is execution authority).

<!-- #458: this body is the FORK PROMPT. `context: fork` + `agent:` have already
     taken effect by the time it is in context — the harness supplies the agent's
     system prompt, pinned model, and Write/Edit denial. The procedure (checklist,
     artifact format, return contract) lives in `agents/preship-verifier.md`, the single
     source; the main-session duties (tier resolution, the verbatim artifact
     write, dispatch-lint, the failure protocol) live in the command wrapper.
     Keep this body to what is genuinely fork-specific, or it is paid for in
     context on every run. Rationale: docs/specs/2026-05-19-devagent-plugin-design.md §7.5. -->

The procedure lives in `agents/preship-verifier.md` — your system prompt. This body
only resolves the inputs and hands off.

## Resolve your inputs, then execute

You have no conversation history — that is the point. Resolve everything from
disk and state:

1. The invoking session names the PROJECT and ISSUE DIR. If it did not, resolve
   them: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/where.sh" "${DEVAGENT_ACTIVE_PROJECT:-<project>}"`
   (prints `Active issue: Issue-N`; the issue dir is `<devdoc_dir>/Issue-N`, where
   `devdoc_dir` is the project's key in `~/.claude/devagent/config.toml`; an env-pinned session exports
   `DEVAGENT_ACTIVE_PROJECT` / `DEVAGENT_ACTIVE_ISSUE`, which take precedence).
2. Read `<issue-dir>/issue.md` (the acceptance criteria under verification) and
   `<issue-dir>/mr.md` (the claims you cross-check). Only when the project has
   required CI checks (#1097), also `<issue-dir>/imPlan.md`, for the test names
   rule 1a asks for: that rule's first call prints the checks, and
   `required checks: (none)` means it has none.
3. Read the review and redmr reports whose paths the invoking session gave
   you (the findings input). Invoked directly, run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" reports <project> <Issue-N> <issue-dir>`
   and read every path it prints: each step's chain since its last full run,
   highest last, the last being the verdict input; `none` means that step has
   no report.
4. Get the push content. Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`
   (`<Issue-N>` is the issue dir's basename), then work the literal diff spec
   `<baseline_sha>..<SHA>` with `git -C "<tree>"`, both values from its lines.
   When it exits non-zero, or `baseline_sha=` is empty, halt and report: never
   verify another tree.
   `<SHA>` is the 40-hex head the invoking session pinned and wrote into your
   prompt (#885). Not given one, use `<baseline_sha>..HEAD`.
5. Write nothing. Run your system prompt's five verifications and RETURN the
   complete `preship.md` body as your final message. The invoking session writes
   it to disk verbatim — authorship stays with you.
   Keep to the report grammar in your system prompt's Artifact format (#1240):
   headings, `### ` items with their `tests:`/`fix files:` lines, and the
   `Pinned head:`/`Tree at end:` lines above `Verdict:`.
   When the invoking session passes `mode: delta` with the path of
   `.preship-delta` and the path of the bound report (the last passing run's
   report), also follow your system prompt's `## Delta mode` (#1241).

Stamp the header your system prompt specifies. The wrapper normally tells you
what to stamp (its rc-2 path — the #291 inherit escape — rides this skill and
says `inherit (per-issue)`); invoked directly with no instruction, stamp
`model: inherit` — this fork runs at the session model, since the agent
definition deliberately carries no pin.

## Templates referenced

- None directly (the artifact is free-form with the mandatory header;
  review/redmr artifacts are inputs, not templates).
