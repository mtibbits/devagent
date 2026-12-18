---
description: List every Claude session on this machine and the machines in [hosts], or start a background session for an issue on one of them
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "--list | <project> <issue> [<host>]"
---

# /devagent:launch

**Usage:** `/devagent:launch --list` | `/devagent:launch <project> <issue> [<host>]`

`--list` prints one table of every Claude Code session, interactive and
background, on this machine and on each machine named in a `[hosts.<name>]`
table of `config.toml` (see `docs/configuration.md`, "Hosts"). Every machine is
asked at the same time, so the slowest one sets the wait. The listing is
read-only: it starts, stops and resumes nothing.

`<project> <issue> [<host>]` starts one background session for that issue,
pinned to the project and issue (see "Start a session" below). With no host it
starts on the one machine that has the issue (see "Which machine has the
issue"); with a host it starts there, unless another machine has the issue.
Any other argument prints the usage.

## Run the script

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/launch.sh" --slash $ARGUMENTS
```

Run it with the Bash tool's `timeout: 150000`: a start may take up to about 115
seconds: a 20-second ask of every machine at once, plus a 2-second grace, then
the start's 90-second bound plus its grace. That is close to the tool's
120-second default.

Relay by exit status:

- **0**: print stdout verbatim.
- **2**: print stderr, then stop. A `--watch` request lands here: the line
  names the installed script to run in a terminal (see below). So does an
  issue whose `WBS.md` row here lists two or more platforms, holds a malformed
  `platform` or unreadable metadata, or disagrees with another row naming it,
  or a `WBS.md` that cannot be read (see "The issue's platform").
- **3** or **4**: print stderr, then stop. The config has a bad `[hosts]` or
  `[launch]` value (3), or is unreadable or not valid TOML (4); see
  `docs/configuration.md`, "Hosts".
- **5**: a prerequisite is missing (`timeout`, `python3`, or a TOML parser for
  `python3`: tomllib on 3.11+, else tomli). Print stderr, then stop.
- **6**: a start could not use the target: ssh failed or gave no answer in
  time, devagent is not installed there or too old to answer, the project is
  not configured there or has no origin issue source, devagent's config, state
  file or session list there cannot be read, or the target runs Windows. Also
  when the named machine gave no answer to the ask, or no machine that
  answered has the issue while some gave none, or when the issue has a
  `platform` and the chosen machine is too old to report its platform. Print stdout (the ask's lines),
  then stderr, then stop.
- **7**: the target refused for its state: a session already sits in the
  project's tree there, or the issue's checklist there is finished. Also when
  two or more machines have the issue, a machine other than the named one has
  it, or none has it and no host was named, or when the issue's platform
  excludes the chosen machine. Print stdout (the ask's lines),
  then stderr, then stop.
- **8**: the start failed: Claude Code there does not trust the folder,
  `claude --bg` exited with an error, or the new session did not appear in the
  session list or appeared as `failed`. Print stdout (the ask's lines), then
  stderr, then stop.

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
  note that Claude Code stops an idle background session after about an hour
  (seen for a finished session; one waiting on a question kept running);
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

## Start a session

`/devagent:launch <project> <issue> [<host>]` starts one background session
for `<issue>` of `<project>` on the machine that has it, or on `<host>`:

1. On this machine, before any connection, it checks that `<project>` is
   configured here with an origin issue source (`issue_source.backend`, `.repo`
   and `.dir_prefix`), that `<issue>` is a positive whole number, and, when a
   host is given, that `<host>` names this machine or a `[hosts]` entry with
   `ssh`. Each refusal is one line, exit 2 (a wrong argument count also prints
   the usage block). It then reads the issue's `platform` from this machine's
   `WBS.md` (see "The issue's platform"): a refusal there is exit 2 too, and a
   missing `devdoc_dir`, `WBS.md` or row prints a warning and goes on.
2. It asks every machine at once whether it has the issue (see "Which machine
   has the issue"): this machine directly, every `[hosts]` entry with `ssh`
   over the one hardened ssh call, which finds that machine's installed
   devagent (the highest version in its `installed_plugins.json`) and runs that
   copy's `launch-target.sh --ask`. An ask only reads: it writes and starts
   nothing. The answers pick the machine, or refuse.
3. It runs the target half on that machine the same way. Only the project,
   the issue number and the time budget (with `--ask` before them for the ask)
   cross the remote shell, each quoted for it.
4. On the target, it drops the launching session's identity from the
   environment (Claude Code's per-session variables, `DEVAGENT_ACTIVE_*`, the
   unattended and watchdog markers), so none of those reaches the new one. The
   list names what Claude Code 2.1.346 sets; see "Stated limits".
5. The start refuses a Windows target before reading anything further (the
   ask reads config, state and checklist there), then reads the target's own
   `config.toml` for the project's `source_dir`, `devdoc_dir` and worktree
   root.
6. It reads the target's state file and the cleanup row of the issue's active
   revision block in its checklist, and picks the first command:

   | The target shows | First command |
   |---|---|
   | cleanup `[x]` in the active block | refused: finished (exit 7) |
   | the issue held (active, parked, with saved context, or in `[pulled]`) and a checklist, parked | `/devagent:resume <project> <issue-id>` |
   | the issue held and a checklist | `/devagent:next <project> --auto` |
   | anything else (no state, not named, no checklist) | `/devagent:pull <project> <n> --origin` |

   An unreadable state file is refused (exit 6).
7. It lists the target's sessions (`claude agents --json --all`) and refuses
   (exit 7) when any sits in the project's tree (its `source_dir` or worktree
   root, compared by whole path parts): every interactive session, and every
   background session with a live process or a state other than `done` or
   `stopped`.
8. It starts `claude --bg -n <project>-<n> --settings <pin> -- <prompt>` in
   `source_dir`. The `--settings` value sets `DEVAGENT_ACTIVE_PROJECT` and
   `DEVAGENT_ACTIVE_ISSUE` for that session only, and sets
   `"worktree": {"bgIsolation": "none"}`: from Claude Code 2.1.346 a background
   session's edits in a shared checkout are refused until it enters a worktree,
   and at launch time the busy check keeps other sessions out of the tree (see
   "Stated limits" for when it does not). No file in the project changes. The prompt first checks that
   the pin took, then runs the first command and keeps chaining with
   `/devagent:next <project> --auto` until devagent stops: at a phase break, a
   STUCK step or a question for the operator. It states the worktree
   preference: work in place in the issue's recorded tree. No permission flag
   is passed.
9. It waits for the new session to appear in the session list, by its name and
   an id that was not listed before.
10. It prints how to reach it:

    ```
    launch: started <project>-<n> on <host>
      id:     <id>
      first:  <first command>
      reach:  ssh <dest>, then on that machine: claude attach <id>
    ```

    (for this machine, `reach:  claude attach <id>`).

A busy refusal names each session in the tree. For a background session it says
how to continue it (`ssh <dest>, then claude attach <id>`) and how to end it
(`ssh <dest>, then claude stop <id>`); a `failed` one is removed with
`claude rm <id>`.

Print every start-mode refusal and remedy line for the operator; never run them.
`claude attach`, `claude stop` and `claude rm` are the operator's to run. Every
value from the target is printed with control characters shown as `?`.

## Which machine has the issue

A machine has the issue when its state file names the issue in one of four
places and the issue's checklist there is open (its active revision block's
cleanup row is not `[x]`; a block with no cleanup row is open):

- `active_issue`;
- `[parked]`;
- `[context.<issue-id>]`;
- `[pulled]`: every pull, pinned or not, records the issue there, and cleanup
  removes it.

A machine answers one of three ways: it **has** the issue, it **does not
have** it (no place names it, or its checklist is finished, or there is no
checklist), or it gives **no answer**. A missing state file, `devdoc_dir` or
issue folder is "does not have it"; an unreadable one, or an unreadable
checklist, is no answer. No answer has one reason each: no ssh in
its `[hosts]` entry (`not reachable from here (its [hosts] entry has no ssh)`),
no answer within 20 s, an ssh failure, devagent not installed there, a
devagent without `launch-target.sh`, a devagent too old to answer (#1154's,
which answers the four words with a config refusal; update it), a newer one,
the project not configured there or with no origin issue source, its config,
state file or `devdoc_dir` unusable, an issue id it cannot use, or an
unexpected answer.

This machine is always asked, directly. A `[hosts]` entry with no `ssh` that is
not this machine is never contacted and reads as no answer.

With no host:

- exactly one machine has the issue: the start runs there
  (`launch: nuc has Issue-42 (pulled); launching there`), and each machine
  that gave no answer is named (`launch: warning: desk gave no answer (…);
  Issue-42 may also be there`; an entry with no ssh gets
  `launch: note: desk was not asked (its [hosts] entry has no ssh)`);
- two or more have it: nothing starts, exit 7, and every holder is named
  (`launch: nuc and desk both have Issue-42, so nothing was started; remove the
  stale entries by hand on one of them (see "A stale record" in
  /devagent:launch). Do not run cleanup.`);
- none has it and some gave no answer: nothing starts, exit 6, and the silent
  ones are named: the issue may be there;
- none has it and every machine answered: nothing starts, exit 7, and the line
  asks for a host, listing every machine.

With a host named:

- another machine has the issue (whether or not the named one does): nothing
  starts, exit 7, naming every holder (`launch: nuc has Issue-42 (pulled), so
  nothing was started on desk; launch it there: /devagent:launch devagent 42
  nuc`);
- else the named machine gave no answer: exit 6, with its reason;
- else the start runs there, each silent machine named as above.

Every refusal ends with one line per machine: `has it (<places>)`, `does not
have it`, `does not have it (its checklist is finished)`, `does not have it
(named in <places>, but its checklist is finished)`, `does not have it (named in <places>, but it has no checklist)`,
or `no answer (<reason>)`. Print these lines for the operator; never run them.

## The issue's platform

An issue's row in `WBS.md` may carry `platform` (#1146): `windows`, `linux` or
`macos`, or a `[list]` of them. Launch reads it from this machine's `WBS.md`
(`<devdoc_dir>/WBS.md`), before any connection, and checks it against the
platform the chosen machine reports in its answer to the ask (its `uname -s`:
`Linux` is linux, `Darwin` is macos, `MINGW…`, `MSYS…` and `CYGWIN…` are
windows). Every row that names the issue is read, group rows included.

| What launch finds | What happens |
|---|---|
| no `platform` on the row | the launch goes on, unchecked |
| one platform (`linux` or `[linux]`), and the machine is that platform | the launch goes on |
| one platform, and the machine is another: `launch: Issue-42 needs windows; nuc is linux, so nothing was started` | exit 7 |
| one platform, and the machine's `uname -s` is none of the three, empty or failed: `… nuc is not windows, linux or macos (uname -s: FreeBSD), so nothing was started` | exit 7 |
| one platform, and the machine is too old to report its platform: `… nuc does not report its platform, so nothing was started; update devagent there` | exit 6 |
| two or more platforms: `launch: Issue-42 needs a run on windows and linux, so nothing was started; run it by hand` | exit 2, nothing asked |
| a malformed value: `launch: <path> line 3: platform 'Linux' is not windows, linux or macos, or a [list] of distinct ones; nothing was started` | exit 2, nothing asked |
| a row naming the issue whose metadata cannot be read as written: `launch: <path> line 3: 'macos' has no ':' and is dropped; nothing was started` | exit 2, nothing asked |
| rows naming the issue that disagree: `launch: rows of <path> that name Issue-42 disagree on platform (lines 3 and 7), so nothing was started; keep one row` | exit 2, nothing asked |
| `WBS.md` cannot be read (a folder, no permission, not UTF-8): `launch: cannot read <path> (…), so nothing was started; Issue-42's platform cannot be checked` | exit 2, nothing asked |
| `devdoc_dir` is set here but `config_get` fails reading it: `launch: devdoc_dir for devagent cannot be read on this machine, so nothing was started; Issue-42's platform cannot be checked` | exit 2, nothing asked |
| no row names the issue: `launch: warning: no row of <path> names Issue-42, so its platform is not checked` | the launch goes on |
| no `WBS.md`: `launch: warning: no WBS.md at <path>, so Issue-42's platform is not checked` | the launch goes on |
| `devdoc_dir` is not set here: `launch: warning: devdoc_dir is not set for devagent on this machine, so Issue-42's platform is not checked` | the launch goes on |

The same check applies to a named host and to the holder chosen with no host.
A refusal starts nothing: at most the read-only asks have run. Nothing from
`WBS.md` is sent to any machine. There is no flag to skip the check: fix the
row, or launch on a machine of the right platform.

## A stale record

When two machines have an issue, one of them holds a stale record: say, the
issue was pulled there once and finished elsewhere. Remove it by hand, on that
machine, with no session for the project running there, without devagent's
lock: in `~/.claude/devagent/state/<project>.toml`, delete the issue's entries
in `[pulled]`, `[parked]` and `[displaced]`, its `[context.<issue-id>]` table,
and `active_issue` if it names the issue.

If the two names are one machine (a `[hosts]` entry that reaches this machine
under another hostname, beside its own row), there is only one copy: fix the
hostname in `[hosts]` and delete nothing.

Do not run cleanup to clear it: cleanup marks the issue's checklist finished
and commits that to the devDoc, so every machine would then read the issue as
finished.

## What a target needs

- This devagent or later, installed (an older one is refused, naming its
  version and path). When the issue has a `platform`, a machine needs this
  devagent or later to report its platform; an older one is refused (exit 6).
- `python3` on the `PATH` of a non-login ssh command (`~/.local/bin` is added).
- Claude Code with `claude --bg`. The worktree-guard setting was measured on
  2.1.346 to 2.1.348; how an older Claude Code treats it is not recorded.
- `python3` with a TOML reader (`tomllib`, Python 3.11 or later, or `tomli`),
  and `timeout`.
- The project's folder trusted by Claude Code once: run `claude` in it and
  accept the trust prompt. Trust is per git root, so one acceptance covers the
  project's worktrees in that repository.
- Not Windows: a Windows target is refused (exit 6), and a Windows machine
  cannot be reached over ssh at all (see below).

## Stated limits

- The pin holds across `claude stop <id>` and `claude attach <id>`: an attached
  session still works its launched issue.
- `claude stop <id>` ends a session; the next launch then starts.
- A session left waiting after a phase break has read `done` with a live
  process (Claude Code 2.1.346 and 2.1.348) and once `blocked` with a live
  process (2.1.348); a session that finished its work reads `done` with a live
  process too. A session waiting on a question reads `blocked`. Every one of
  them is counted until it is stopped (`claude stop <id>`); only the `done`
  case has been seen to end for idling (below).
- Idle end (Claude Code 2.1.346): a `done` session with a live process is ended
  after about an hour idle and then reads `done` with no process, so launch no
  longer counts it and a new launch for the tree starts; `claude attach <id>`
  still reaches it. A `blocked` session waiting on a question was not ended,
  even after six hours: it stays counted until it is answered or stopped.
- `claude stop <id>` on a `done` session leaves it `done` with no process, not
  `stopped`; it leaves the counted set either way.
- After a phase break, the busy refusal is the normal answer. To go on in the
  same context, `claude attach <id>`; for the fresh session the phase break
  intends, `claude stop <id>` and launch again, which picks
  `/devagent:next <project> --auto` from the held state.
- Two launches at the same moment for one project on one machine are not
  serialised: both can pass the busy check.
- The worktree guard is off only for the launched session, and the busy check
  keeps other sessions out of the tree only when it runs. After an idle end a
  new launch starts while the old session can still be attached, and two
  launches at the same moment can both start: either way two sessions can then
  edit one checkout. The setting holds across `claude stop` and
  `claude attach` (recorded on Claude Code 2.1.348).
- Logouts and reboots: a background session survives the ssh session that
  started it when that logs out. It does not come back by itself after a
  reboot; `claude attach <id>` and `claude respawn` are the ways back, untested
  after a reboot.
- Launches on different machines at the same moment can both pass the ask.
  The window runs from the ask until the started session's pull writes
  `[pulled]` on the target, and stays open if that pull never finishes
  (quarantine, hold, a tracker failure, a waiting prompt): meanwhile a launch
  for another machine passes the ask, which does not list sessions.
- An issue pulled before #1155 counts only through `active_issue`, `[parked]`
  and `[context]`; another machine with such a copy reads as not having it
  once those are gone.
- A machine that gives no answer may hold another copy; a warning names it.
- A `[hosts]` entry that reaches this machine under another hostname is asked
  twice and reads as a second copy.
- Only the target's tree is checked. A launch for this machine from a Claude
  session inside the project's tree is refused, and that refusal names
  the session running launch itself (`interactive …`): launch from outside the
  tree, or for another machine. A session working on the project from
  another folder is not seen.
- Windows targets are refused (exit 6); start a session there by hand. So an
  issue whose `platform` is `windows` cannot be launched at all: on Windows it
  passes the platform check and the Windows refusal stops it.
- The platform check reads this machine's copy of `WBS.md`: a `platform` added
  on another machine and not yet pulled here is not seen (#1148).
- An issue held on a machine of the wrong platform cannot be launched
  anywhere: the holder is refused, and another machine is refused because the
  holder has it. Finish it by hand on that machine.
- A row naming the issue whose metadata the parser cannot read as written
  (`meta_unreadable`, such as a missing comma) refuses. A missing comma that
  swallows the `issue` key itself leaves no row naming the issue, so launch
  warns, names the unreadable line, and goes on unchecked.
- The variables dropped from the environment are a fixed list, last measured on
  Claude Code 2.1.346 (a Linux background session, and a VS Code extension
  session on Windows). A per-session variable that a newer Claude Code adds
  reaches the started session until devagent lists it.
- Launching from a Windows machine (Git Bash) to a Linux target was recorded
  once: Claude Code 2.1.346 with Windows OpenSSH 9.5p2.
- The started session is not marked unattended (`DEVAGENT_UNATTENDED`, #961):
  it asks its questions in the session instead of holding them, the watchdog
  does not watch it, and the commands that refuse in a marked session run.
- A Claude session can run this command itself, not only the operator: the
  busy check is what stops a second start for the same tree.

## What a remote machine needs

The command runs `ssh` with `BatchMode=yes` and `StrictHostKeyChecking=yes`, so
each `ssh` destination must already be in `known_hosts` and log in with a key
and no prompt. For `--list` the far side runs `claude agents --json --all`
through `sh`, with `~/.local/bin` added to the end of `PATH`; a start runs
`python3`, `bash` and the installed `launch-target.sh` there (see "What a
target needs"). On Windows the default program
is Windows' own OpenSSH (`%SystemRoot%\System32\OpenSSH\ssh.exe`) when it
exists; `[launch] ssh_program` overrides it. A Windows machine cannot be
queried remotely: give its entry no `ssh`.

Each machine's query is cut off after 20 seconds. Set
`DEVAGENT_LAUNCH_QUERY_SECS` (a whole number from 1 to 600) for one run to
change that bound. It changes `--list` only: the ask before a start is a fixed
20 seconds.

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
