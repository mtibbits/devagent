---
description: List every Claude session on this machine and the machines in [hosts], waiting ones first
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "--list"
---

# /devagent:launch

**Usage:** `/devagent:launch --list`

Prints one table of every Claude Code session, interactive and background, on
this machine and on each machine named in a `[hosts.<name>]` table of
`config.toml` (see `docs/configuration.md`, "Hosts"). Every machine is asked at
the same time, so the slowest one sets the wait. Read-only: it starts, stops and
resumes nothing. Starting sessions comes with the launch issue that follows;
today any other argument prints the usage.

## Run the script

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/launch.sh" --slash $ARGUMENTS
```

Relay by exit status:

- **0**: print stdout verbatim.
- **2**: print stderr, then stop. A `--watch` request lands here: the line
  names the installed script to run in a terminal (see below).
- **3** or **4**: print stderr, then stop. The config has a bad `[hosts]` or
  `[launch]` value (3), or is unreadable or not valid TOML (4); see
  `docs/configuration.md`, "Hosts".
- **5**: a prerequisite is missing (`timeout`, `python3`, or a TOML parser for
  `python3`: tomllib on 3.11+, else tomli). Print stderr, then stop.

## The table

Columns: `HOST  KIND  STATE  NAME  FOLDER  AGE  ID`.

- **HOST** is the `[hosts.<name>]` name, never the hostname. This machine is
  the entry whose `hostname` matches it (ignoring case); with no such entry its
  rows read `local`.
- **KIND** is `interactive` or `background`. **STATE** is the session's
  `state` (background) or `status`, with `: <what it waits for>` appended when
  Claude Code reports one. A blocked background session with no process left
  reads `blocked (no process)`.
- **FOLDER** is the last part of the session's folder; **AGE** is the time
  since it started; **ID** is the background session's id.
- A field Claude Code did not report, or reported in an unexpected shape,
  shows `?`. Control characters in any cell show as `?`.

Background sessions that are `blocked` or `failed` are flagged with `!` and
listed first. Finished (`done`) and `stopped` sessions are left out.

After the table come:

- for each flagged `blocked (no process)` session, the command that resumes it
  (`to resume <id> on <host>: ssh <dest>, then claude attach <id>`), then once a
  note that Claude Code stops an idle background session after about an hour;
- for each flagged `failed` session, the command that removes it
  (`to remove <id> on <host>: … claude rm <id>`);
- one line for each machine that gave no rows: `no sessions`, `not reachable
  from here (its [hosts] entry has no ssh)`, `no answer within <N> s`,
  `ssh exit <rc>: <its last error line>`, `claude exit <rc>: …`, or
  `unreadable output`;
- with no `[hosts]` machines, a line saying none are configured.

Print these lines for the operator; never run them. An id outside letters,
digits, `.`, `_` and `-`, or starting with `-`, is never put in a command line: the line says
`(id not shown: unexpected characters)` instead.

## What a remote machine needs

The command runs `ssh` with `BatchMode=yes` and `StrictHostKeyChecking=yes`, so
each `ssh` destination must already be in `known_hosts` and log in with a key
and no prompt. The far side runs `claude agents --json --all` through `sh`,
with `~/.local/bin` added to the end of `PATH`. On Windows the default program
is Windows' own OpenSSH (`%SystemRoot%\System32\OpenSSH\ssh.exe`) when it
exists; `[launch] ssh_program` overrides it. A Windows machine cannot be
queried remotely: give its entry no `ssh`.

Each machine's query is cut off after 20 seconds. Set
`DEVAGENT_LAUNCH_QUERY_SECS` (a whole number from 1 to 600) for one run to
change that bound.

## Watching in a terminal

`--watch [SECS]` redraws the table SECS seconds (default 30) after each one
until Ctrl+C, which exits 130. A slash command cannot redraw, so
`/devagent:launch --watch` refuses and prints the exact path of the installed
`launch.sh` to run instead. Git Bash has no `watch` command, and does not need
one. From any terminal, this finds the installed copy through
`${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json` and runs it:

```bash
s="$(python3 - <<'EOF'
import json, os, sys
root = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
try:
    with open(os.path.join(root, "plugins", "installed_plugins.json"), encoding="utf-8") as fh:
        plugins = json.load(fh).get("plugins", {})
except (OSError, ValueError, AttributeError):
    plugins = {}
paths = [e.get("installPath") for k, v in plugins.items() if k.split("@")[0] == "devagent"
         for e in (v if isinstance(v, list) else []) if isinstance(e, dict)]
paths = [p for p in paths if isinstance(p, str)
         and os.path.isfile(os.path.join(p, "scripts", "launch.sh"))]
if not paths:
    sys.exit("devagent's launch.sh not found: no devagent installPath in installed_plugins.json")
print(os.path.join(paths[0], "scripts", "launch.sh").replace("\\", "/"))
EOF
)" && bash "$s" --watch 30
```
