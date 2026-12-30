---
description: Record, list or check issue dependencies (Issue-A depends on Issue-B).
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[--project P] <A> [--origin|--fork] on <B> [--origin|--fork] | check <issue> [--origin|--fork] | list"
---

# /devagent:depends

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

Record, display or check dependencies between issues.

## Forms

- `/devagent:depends <A> [--origin|--fork] on <B> [--origin|--fork]` — record that Issue A depends on Issue B.
  Either side may be a bare number: the one existing `<dir_prefix><number>` dir,
  else the default source's issue, so an issue not yet pulled can be named (#1098).
- `/devagent:depends check <issue> [--origin|--fork]` — say whether each
  dependency recorded for the issue is satisfied ("check", below).
- `/devagent:depends list` — print the dependency graph for the active project.
- `/devagent:depends --project P list` — print the graph for a named project (`--project` is the ONLY way to name a non-active project; a bare first token is parsed as Issue A).

## Behavior

- Refuses to create a cycle (direct or transitive).
- Idempotent: re-recording the same edge is a no-op.
- Refuses self-dependency.
- `/devagent:ship` warns before it pushes, naming each recorded dependency that
  is not satisfied and why; the decision and the reasons are `check`'s, below.
  With `--strict-deps` it stops instead (exit 2, no MR opened). It also warns, or
  stops, on a dependency file it cannot read. On a code backend other than GitHub
  no dependency is decided, so each one warns. `DEVAGENT_MERGEMR_READ_SECS` bounds
  each read, as for `check`.

## check

`/devagent:depends [--project P] check <issue> [--origin|--fork]`

Answers, for one issue, the question rule 7 of `/devagent:mergemr` asks before a
merge: is each dependency satisfied? Both use one function, as `/devagent:ship`'s
warning does, so the answers agree.
Unlike mergemr, `check` does not stop at a failed read: it reports that dependency
and goes on. It writes nothing: no state, no checklist, no tracker. (As with every
devagent script, an unattended session's watchdog progress mark still moves, #932.)

It prints one row per dependency, in the dependency file's order, with exactly
three TAB-separated fields: `<dep><TAB><status><TAB><reason>`. A tab inside a
reason prints as a space. For example:

```
Issue-101	satisfied	
Issue-102	waiting	PR open
Issue-103	unknown	could not read Issue-103 tracker state: timed out after 20s
```

An issue with no recorded dependencies prints nothing and exits 0. The rows are
printed together at the end, so a check that is killed prints none.

| Status | Reason |
|---|---|
| `satisfied` | empty, so the row ends in a TAB: its recorded PR is merged, or a linked PR is, or its tracker issue is closed as done |
| `waiting` | `PR open`, `PR closed unmerged`, `open, no PR` or `closed: <why>` (the tracker's reason, else its state class) |
| `unknown` | a read decided nothing; one of the texts below |

- `could not read <dep> PR state: <err>`
- `could not read <dep> PR state: unrecognised mr-state output '<out>'`
- `could not read <dep> PR state: the state file cannot be read`
- `could not read <dep> PR state: not a valid issue id`: the recorded name holds a
  character other than a letter, a digit, `_` or `-`; no tracker is asked
- `could not read <dep>[, <dep>…] linked PRs: <err>`: one read covers the
  dependencies of one tracker repo, and each of them carries this text
- `could not read <dep> tracker state: <err>`
- `could not read <dep> tracker state: no issue tracker configured`
- `could not read <dep> tracker state: unrecognised state-class output`
- `cannot read <dep> tracker state on <backend>`: the tracker has no `state-class`
- `dependencies are not decided on the <backend> code backend`: rule 7 runs on
  GitHub only (`(none)` when the project names no code backend)

The exit codes belong to this form alone: the recording form's 3 means an issue
cannot depend on itself.

| Exit | Meaning |
|---|---|
| 0 | every row is `satisfied`, or there are no rows |
| 1 | an unknown project, an internal error, or a dependency file it cannot read: the file does not open or is not TOML (one bad table stops the check for every issue, and the message gives its line), or a hand edit left the issue's `depends_on` in another form than one line of names, or with CR line endings |
| 2 | a usage error: no issue, or an argument that is no issue id (`Isue-5`) |
| 3 | at least one row is `waiting` or `unknown` |
| 9 | refused by the trust policy |
| 10 | a trust check could not run: retry later |
| 11 | the issue is quarantined |
| 15 | the bare number names more than one issue |

Read the rows before you retry on 3. An `unknown` can be permanent: the last two
reasons above do not change until the project's configuration does, and an invalid id
not until the dependency file does.

Each read is bounded by `DEVAGENT_MERGEMR_READ_SECS` (default 20 s); a call that
ignores the first signal gets up to 5 s more. There is one read for each dependency with a
recorded PR, one for each tracker repo of the others, and one for each dependency
still undecided, one after another. So when every read times out, a check takes that
many times the bound. Under a trust policy the trust check's own account lookup comes
first, outside this bound.

## Invocation

Run the entry script with the parsed arguments:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/depends.sh" $ARGUMENTS
```
