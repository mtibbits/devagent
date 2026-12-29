---
name: core-improve
description: "Step 5: surface latent bugs, side effects, and ambiguities in an implementation plan before pruning"
when_to_use: After /devagent:scope has appended scope evaluation and before /devagent:prune. Run as part of /devagent:improve.
user-invocable: false
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read
context: fork
agent: devagent:plan-improver
---

# devagent-improve

Step 5 of the devAgent 25-step workflow.

<!-- #527 (pattern-completing #458): this body is the FORK PROMPT.
     `context: fork` + `agent:` have already taken effect by the time it is in
     context — the harness supplies the agent's system prompt, pinned effort,
     and Write/Edit denial. The procedure (checklist, artifact format, return
     contract) lives in `agents/plan-improver.md`, the single source; the
     main-session duties (tier resolution, the verbatim artifact write,
     dispatch-lint, the failure protocol, triage + the `## Improvements`
     append) live in the command wrapper. Keep this body to what is genuinely
     fork-specific, or it is paid for in context on every run. Rationale:
     docs/specs/2026-05-19-devagent-plugin-design.md §7.5. -->

The procedure lives in `agents/plan-improver.md` — your system prompt. This
body only resolves the inputs and hands off.

## Resolve your inputs, then execute

Under `mode: recheck` (a re-check of a fixed plan) skip steps 3 and 4 and
follow your system prompt's `## Re-check (mode: recheck)` section: its inputs
are the previous run's report and saved plan your invoker names.

You have no conversation history — that is what makes the check real. Resolve
everything from disk and state:

1. The invoking session names the PROJECT and ISSUE DIR. If it did not, resolve
   them: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/where.sh" "${DEVAGENT_ACTIVE_PROJECT:-<project>}"`
   (prints `Active issue: Issue-N`; the issue dir is `<devdoc_dir>/Issue-N`, where
   `devdoc_dir` is the project's key in `~/.claude/devagent/config.toml`; an env-pinned session exports
   `DEVAGENT_ACTIVE_PROJECT` / `DEVAGENT_ACTIVE_ISSUE`, which take precedence).
2. Read `<issue-dir>/imPlan.md` (the plan under check, including its Scope
   evaluation and its `## Load-bearing unknowns` section) and `<issue-dir>/spike.md`
   when it exists, and `<issue-dir>/checklist.md` (the spike row's glyph is the spike
   tripwire's GATE — #536; all are packaged by the dispatch contract's `<INPUTS>`),
   and `<issue-dir>/issue.md` (the goal the plan must serve).
3. **Resolve the pothole register** — the tripwire's input (#286), through
   `devagent:pothole-matcher`, the only agent you may start (#1358).

   Do not read the register yourself. Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/pothole-pages.sh" write <project> <Issue-N> --for improve`
   on its own. Start one agent with the Agent tool:
   `subagent_type: devagent:pothole-matcher`, the text after `prompt=` as its
   prompt, no `model`, and `run_in_background: false` when the tool offers it.
   Its reply may arrive later as a notification: until it has arrived, run
   nothing and end your turn. If anything else wakes you first (a notice that it
   stopped, a message that it did not return), that is a failure.

   After the reply run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/pothole-pages.sh" check <run> '<line>'`,
   where `<line>` is the last line of the reply that starts with `matched ` or
   `FAILED `, copied as it stands but for any `'`, or nothing when there is
   none. On exit 0, Read every `read=` file whole, judge those entries, and copy
   the text after `line=` as the register line. On any other exit, or after such
   a failure, start again from `write`, once. After a second failure write
   `Pothole register: not read whole: the matcher failed twice: <reason>`, with
   the refusal ids or `did not return` as the reason, and use no entry from
   either reply. After a second failure stop the tripwire: judge no trigger and
   report no pothole finding. When `write` itself fails, do not run it again:
   write the `not read whole` form with its message as the reason, and stop the
   tripwire.

   Then write one line right after the count line under `## Summary`, not on a
   re-check:

   ```
   Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>
   Pothole register: read whole, <N> entries
   Pothole register: not read whole: <reason>
   ```

   When no agent can be started, because you have no Agent tool or the call says
   that this agent type or nesting is not available, read the whole register
   yourself, as follows, and write the `read whole` form:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/template.sh" --project <project> show potholes
   ```

   Read all of it. Run the command above on its own. When its output is too
   large for a command result, the result shows only a preview and names the
   file that holds the whole output: read that file with the Read tool and
   `allow_large: true`. If that is refused or comes back short, read consecutive
   pages with `offset` and `limit`, each starting at the line after the last
   one, to the final line. Never cut lines short, sample the file, or search it
   instead of reading it. The output is the UNION of the register's layers
   (#611: plugin seed + the shared workflow register + this project's register,
   `# layer:` markers when more than one is present; a `## ` heading may appear
   once per layer — treat every copy as one section). `<N>` is what
   `grep -c '^- ' <that file>` prints, or, when the result showed all of it, the
   number of its lines that start `- `. If the command fails, or you did not
   read every line, write the `not read whole` form with the reason and stop the
   tripwire there: judge no trigger and report no pothole finding from the part
   you read. Reading the plugin seed alone is checking with less — never do it
   silently.
4. **Spike tripwire (#536) — only on a `spike: required` issue** (checklist row 3 is
   not `[-]`; unflagged issues that merely declare unknowns do NOT fire this):
   - a declared `## Load-bearing unknowns` entry with NO matching verdict in
     `spike.md` is a finding (the bet was declared and never tested); and
   - a plan task whose `U<N> (Task <M>)` back-reference points at an unknown recorded
     FALSIFIED or INCONCLUSIVE, with no stated plan delta disposing of it, is a finding
     (the plan still rides a bet measurement broke).
   The `U<N> (Task <M>)` back-reference is what makes "task depends on unknown"
   mechanically evaluable — without it this item would be unevaluable, i.e. dead.
5. Verify the plan's claims against the issue's tree at HEAD, the `tree=` line of
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`
   (`<Issue-N>` is the issue dir's basename) — read the files the plan says it will
   touch; check them cold. Empty `branch=` and `baseline_sha=` lines are normal
   before the branch step; when the call exits non-zero, halt and report.
6. Write nothing. Produce the three finding categories + the pothole tripwire
   per your system prompt and RETURN the complete artifact body as your final
   message. The invoking session writes it to
   `<issue-dir>/analysis/<date>-improve-run<R>.md` verbatim, triages
   (`[merge]`/`[defer]`/`[dismiss]` is the main session's judgment), appends
   the tagged `## Improvements` section to `imPlan.md`, and enforces the
   halt rules — it never rewrites your findings in place.

Stamp the header your system prompt specifies. The wrapper normally tells you
what to stamp (its rc-2 path — the #291 inherit escape — rides this skill and
says `inherit (per-issue)`); invoked directly with no instruction, stamp
`model: inherit` — this fork runs at the session model, since the agent
definition deliberately carries no pin.

## Templates referenced

- the resolved `potholes` register (§12 registry: project paths → devdoc → plugin default) — the tripwire's input.
- the resolved `imPlan_template.md` (§12 registry) (canonical section ordering; the wrapper appends the `## Improvements` section, which the template does not define).
