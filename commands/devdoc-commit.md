---
description: Commit the devDoc work nobody is editing on this machine, one commit for each item, and report what was held back and why
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[--here] [--quiet <minutes>] [--time-limit <seconds>] [--unattended | --list | --item <machine>:<item>... | --hold <machine>:<item>...]"
---

# /devagent:devdoc-commit

Commits, on this machine, the devDoc changes nobody is editing. Each item (an issue
folder, a capture, `WBS.md`, a pothole register) is committed whole, in a commit of its
own, once nothing in it has changed for the quiet time. The rest is held back and
reported with every reason. The rules for an item are in the spec, §3.3, "Quiet items
(#1388)". The command never pushes and contacts no other machine.

| Option | Meaning |
|---|---|
| `--here` | This machine only. The same as leaving it out today; a scheduled job for one machine should pass it, because a later version contacts others without it (#1413). |
| `--quiet <minutes>` | The quiet time, a whole number from 1 up. Default: `[defaults] devdoc_quiet_minutes` in `config.toml`, else 90. |
| `--time-limit <seconds>` | Start no further item after this long, a whole number from 1 up. Default: 300. |
| `--unattended` | Ask nothing and judge nothing: commit the quiet items and report the rest. |
| `--list` | List every item with its age, what holds it and whether it is in flight. Commit nothing. |
| `--item <machine>:<item>` | Commit this item and no other, also when it is not quiet, is too large, or was flagged for a key or a deletion. Repeat it for more items. Refused in a session marked as unattended (`DEVAGENT_UNATTENDED`). |
| `--hold <machine>:<item>` | Commit the quiet items but not this one. Repeat it for more items. |

The last four exclude each other. `<machine>` is the name the report gives this machine:
its `[hosts]` name, else `local`. Any other machine is refused.

## Quoting a name

Write each `<machine>:<item>` in single quotes, and write a single quote inside it as
`'\''`. Never use double quotes, and never paste the operator's words into the command
line unquoted: a name can hold a `$` or a backtick, which the shell would run.

## The first call

Add the operator's options (the text after the command: `$ARGUMENTS`), each name quoted
as above:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/devdoc-commit.sh" --slash <options>
```

Set the Bash tool's `timeout` to 400000. With `--time-limit <s>` it is
`(<s> + 100) * 1000`, at most 600000; above 500 seconds, give the operator the command to
run in a terminal instead.

With no choice among the last four options, `--slash` makes this call a listing. In a
session marked as unattended it makes it an `--unattended` run, which commits.
`--unattended`, `--item` and `--hold` from the operator act on this call, with no listing
before it: `--hold` commits every other quiet item at once.

Relay the report as it is. Then stop if its first line does not say `listing`, or if the
operator gave `--list`.

## After a listing

Act on how the listing ended:

- **failed**: relay it and stop.
- **A row says `the time limit passed`**: the listing is not whole. List again with a
  longer `--time-limit`, and commit nothing until a listing has no such row.
- **Rows that say `not read`**: relay them and go on. Nothing there is committed.

Then judge which items look unfinished: the quiet ones, and those held only because they
were changed recently. An item can become quiet between the two calls, and is then
committed. An item in flight (pulled, active or parked, or an unfiled capture) is not
unfinished for that alone.

## The second call

Without `--slash`, with the operator's `--here`, `--quiet` and `--time-limit`, and one
`--hold` for each item you hold back:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/devdoc-commit.sh" <options> --hold '<machine>:<item>'
```

Leave out `--hold` when you hold nothing back. Relay the report and say why you held back
each item. When the call fails because a held-back name matches no changed item, the
devDoc changed meanwhile and nothing was committed: list again, once.

An item you would hold back may be printed with a `?` in its name, and then perhaps
cannot be named (below). If so, do not make this call without its `--hold`, which would
commit it: commit nothing, and tell the operator which item it is.

Then name what is left that only naming would commit: items that are not quiet, are too
large, or were flagged for a key or a deletion. Use `--item` only for an item the operator
names in this conversation, never on your own judgment.

## The result

The last line and the exit status agree: `0` **done**, `3` **incomplete**, `1` **failed**.

- **done**: nothing is left but items still being edited, and items of a project whose
  commits are off.
- **incomplete**: something else is left, and its row says why. A run with `--hold` ends
  this way because of the item you held back, which is expected.
- **failed**: the last line gives the reason. Relay stderr too. When the line says that
  some items may have been committed, list again to see what is left.

Control characters in a name are printed as `?`, so a name printed with a `?` may not be
the real one and then cannot be named. A listing says `in flight` only for an item that
is, and does not look it up for an item it reached after the time limit.

## From a scheduler

The script needs no Claude session. Give the scheduler this line, with the plugin's own
path in it:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/devdoc-commit.sh" --here --unattended

The path of an installed plugin ends in its version. After each upgrade, put the new path
in the scheduled line: until then the job runs the old version, and it fails once that
version's folder is removed.
