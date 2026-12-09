---
description: Record or list issue dependencies (Issue-A depends on Issue-B).
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[--project P] <A> [--origin|--fork] on <B> [--origin|--fork] | list"
---

# /devagent:depends

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

Record or display dependencies between issues.

## Forms

- `/devagent:depends <A> [--origin|--fork] on <B> [--origin|--fork]` — record that Issue A depends on Issue B.
  Either side may be a bare number: the one existing `<dir_prefix><number>` dir,
  else the default source's issue, so an issue not yet pulled can be named (#1098).
- `/devagent:depends list` — print the dependency graph for the active project.
- `/devagent:depends --project P list` — print the graph for a named project (`--project` is the ONLY way to name a non-active project; a bare first token is parsed as Issue A).

## Behavior

- Refuses to create a cycle (direct or transitive).
- Idempotent: re-recording the same edge is a no-op.
- Refuses self-dependency.
- `ship.sh` calls a pre-flight hook (`depends_ship_preflight`) that warns
  when an issue is shipped with unmerged dependencies. Pass `--strict-deps`
  to `/devagent:ship` to escalate the warning to a hard block.

## Invocation

Run the entry script with the parsed arguments:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/depends.sh" $ARGUMENTS
```
