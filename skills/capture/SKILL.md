---
name: capture
description: Draft a pre-issue or epic capture under <devdoc>/Captures/<slug>/
when_to_use: To capture a new idea as an issue or epic draft before filing.
argument-hint: "[issue|epic] <text>"
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
---

# /devagent:capture

Args: `[issue|epic] <free-form text>`

## Behavior

1. Parse args:
   - If first token is exactly `issue`, force-type = issue; remainder = text.
   - If first token is exactly `epic`, force-type = epic; remainder = text.
   - Otherwise, force-type is unset and the model decides.

2. Invoke the **core-capture** skill with the text and (if set) the
   forced type. The skill returns:
   - `type`: `issue` or `epic`
   - `subtype` (if issue): one of `bug feature docs perf chore`
   - `title`: a short title suitable for a slug
   - Optionally: a recommendation block such as
     `"this is 7 epics"` with proposed child titles. When the skill
     recommends a multi-epic split, do NOT call capture.sh seven times
     silently. Print the recommendation, ask the operator which epics
     to author, then author the chosen ones.

3. Call the script for each chosen artifact:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/capture.sh" --type "<type>" --subtype "<subtype>" --title "<title>"
   ```

   For epics, omit `--subtype`. The script prints the slug; record it.

4. For each **issue** draft, after the draft body is written, do
   **Fill the Dependencies block**, then **Propose model tiers** (both below);
   redo both when a revise changes the scope. In a standalone capture, where
   the operator fills the body in later, do them once the body is written,
   before `/devagent:redissue`.
   An epic draft gets no tier proposal.

5. Report each created `Captures/<slug>/draft.md` path to the operator
   and suggest the next step (`/devagent:redissue <slug>` or, for
   epics, `/devagent:scaffold <slug>`).

## Fill the Dependencies block

What an issue draft waits for:

```markdown
## Dependencies
Blocked by: #12, owner/repo#34
Not blocking: #56 (same parser, either order works), #78 (background)
```

Fill it from what you read while capturing; write `none` only after looking.
A related issue that does not block goes on `Not blocking:` with its own reason.
An epic gets no block; use another heading, as filing checks every draft
with this one. Name an unfiled sibling in prose, never as `capture:<slug>`,
refused until #1391; if it is the only one, write `Blocked by: none`.
Correct the draft until this exits 0 (exit 1 or 2 means the check did not run):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/deps.sh" check --slug "<slug>"
```

## Propose model tiers

Write `Captures/<slug>/tiers.toml`; every key is optional:

```toml
thinking = "<token>"
checking = "<token>"
reason_thinking = "<one line: the evidence that decided it>"
reason_checking = "<one line>"
```

- Propose a class only when the draft argues for a tier other than the
  project's (`[project.<name>.step_models]`: the class key, else
  `default`); otherwise omit the key. With no `step_models` table, omit it
  unless the draft argues for a specific model. An empty file proposes nothing.
- A token comes from `model_token_allowlist` (`scripts/lib/flags.sh`),
  never `inherit`.
- `/devagent:file` validates the file before filing and labels only
  departures. A thinking tier is enforced at the draft step only (see
  `commands/pull.md`, *Per-issue model steering*).
- Reaped drafts and children promoted outside `/devagent:crrf` get none.

## Non-goals

This skill does NOT file the issue to any tracker. Filing is the
job of `/devagent:file` and requires the `permissions.push_mr` gate.

## Env contract

The capture/reap scripts read three env vars. There is no automatic loader
yet, so for now the operator exports them in their shell.

| Var | Role | Source |
|-----|------|--------|
| `DEVAGENT_PLUGIN_DIR` | locates scripts + templates; required. | `CLAUDE_PLUGIN_ROOT` — the harness-set plugin root. |
| `DEVAGENT_DEVDOC_DIR` | **governs WHERE the draft is written** (`<devdoc>/Captures/<slug>/`); required. | `[project.<name>].devdoc_dir` in `~/.claude/devagent/config.toml`, for the project you are capturing FOR. |
| `DEVAGENT_PROJECT` | names the project you are capturing FOR. `capture.sh`: optional — fills `{{project}}` and picks up a `[project.<name>.paths]` template override. `reap.sh`: **required** (exit 2), and it keys the ledger `<state>/$DEVAGENT_PROJECT.reaped.toml`. | You type it. |

`stamp-review.sh`, which `/devagent:redissue` runs, needs none of them: it is
given the draft's absolute path. `deps.sh` needs `DEVAGENT_DEVDOC_DIR`.

**Do not derive `DEVAGENT_PROJECT` from `~/.claude/devagent/state/_active.toml`.**
That global pointer names whichever project was last made active, not the one
you are capturing for; deriving from it silently files the draft — and reap's
ledger — under the wrong project.

Example — name the project first, then paste:

```bash
export DEVAGENT_PROJECT="${DEVAGENT_PROJECT:?name the project you are capturing FOR, e.g. devagent}"
export DEVAGENT_PLUGIN_DIR="${CLAUDE_PLUGIN_ROOT:?harness-set; export it by hand in a plain shell}"
DEVAGENT_DEVDOC_DIR="$(python3 "${DEVAGENT_PLUGIN_DIR}/scripts/lib/_toml.py" get \
  ~/.claude/devagent/config.toml "project.${DEVAGENT_PROJECT}.devdoc_dir")" \
  || echo "no devdoc_dir for '${DEVAGENT_PROJECT}' in config.toml" >&2
export DEVAGENT_DEVDOC_DIR
```

That lookup takes a literal TOML key path, not a `sed` regex: a name with
regex metacharacters cannot spill into another project's block, and an
unknown name yields an empty value plus a loud message.
