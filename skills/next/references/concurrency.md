# Concurrent sessions — history and mechanics

Moved from the former next command doc (#439/#452); the operative summary
lives in `../SKILL.md`. This file carries the archaeology: pointer-writer history,
state-atomicity guarantees, and the honored-script list.

## The global project pointer

The global project pointer (`~/.claude/devagent/state/_active.toml`) is
written ONLY by pointer/fallback-resolved `next.sh` invocations (#282) —
an arg- or env-pinned session never touches it, and `pull.sh` never writes
it (its project is always an explicit positional). Consequence: on a
multi-project install the pointer's VALUE effectively freezes — running
`next.sh <other-project>` no longer moves it. To move it deliberately, run
`/devagent:use <project>` (`scripts/use.sh`) — the one legitimate arg-driven
pointer writer (#349): it validates the project, writes the pointer via the
atomic `active_set_project` (#328), and prints the resolved state. The
per-session env pin and a direct `_active.toml` edit remain as the
per-session / fallback alternatives.

## The per-session project pin

The supported per-session pin is a Claude Code `settings.local.json`
env entry in the project directory:

```json
{ "env": { "DEVAGENT_ACTIVE_PROJECT": "<project>" } }
```

The harness injects the variable into every shell, so resolution through
the standard chain (arg → env → pointer) is pinned for that session
without consulting or touching the shared pointer. (Tooling that reads or
edits `_active.toml` directly bypasses the pin. Capture's env contract did
so until #570; it now takes the project from the operator.)

## Per-project state atomicity

Per-PROJECT state is still one file (`state/<project>.toml`): two sessions
on different issues of the *same* project can clobber the shared
`active_issue` scalar — last writer wins; `state_set` emits an advisory
stderr warning, not a lock. As of #96 all multi-key transitions are single
atomic transactions (`state_set_many`) — state can no longer TEAR (A's issue
with B's dir) and the clobber-warn reads in-lock. As of #240/#303 each issue's
`STATE_ISSUE_KEYS` live under `[context.<issue>]` — the authoritative home
read/written by `state_issue_get` / `state_issue_set_many` and snapshotted by
`state_context_save` in `scripts/lib/state.sh` — so the top-level scalars are
only a compatibility mirror for the shared active issue and same-project
sessions can no longer launder one issue's keys into another. The sole
residual is the last-writer-wins PICK of the `active_issue` scalar itself —
avoided entirely by a per-session issue pin.

Sessions also share the devDoc REPOSITORY. Since #749 every devagent write
into it — cleanup's devdoc commit and state GC, the register drain,
`statusreport`'s commit, and `wbs update`/`order`/`exclude`/`init` — serialises on one
lock in the repository's git common dir, and each commit carries only the
paths its writer owns. A second session waits (one `waiting for devdoc lock`
line naming the holder) up to `DEVAGENT_DEVDOC_LOCK_TIMEOUT` seconds, then
stops naming the holder and the stale-lock remedy; a cleanup stopped that way
leaves its row `[~]` and its state kept, ready to re-run. The lock, the
holder record and the remedy are specified in spec §3.3. At the end of each
close, cleanup syncs the repository with its `origin` (#1148): the fetch and
push run unlocked and the merge and move take one short hold, so machines that
share the devDoc through `origin` stay in step; a failed sync warns and shows
in `/devagent:status`. Step 21 (`wbs update`) brings origin in first, without
pushing, with one attempt at the lock (#1149). One cleanup's waits
for this lock share one deadline, so they total at most the bound. Its waits for
git's own `index.lock`, which any other git process can hold, come on top: up to
12 s a close by default (#1056). Still give `next.sh` a
long Bash tool timeout (600000 ms), since a timeout that kills a close after
its mark leaves the row `[x]` with nothing committed.

## The per-session issue pin

The per-session ISSUE pin is the sibling of the project pin above:
`"env": { "DEVAGENT_ACTIVE_ISSUE": "Issue-N" }` in the directory's
`settings.local.json`. It is resolved centrally by `active_resolve_issue_src` in
`scripts/lib/active.sh` (the env resolver; chain arg → env → shared state), and
so is honored by every script that resolves an issue through it — `resume.sh`
dies loud on a pinned mismatch. A pinned session resolves its own issue and
never reads or writes the shared `active_issue` slot.

(The hand-maintained script enumeration that used to sit here was already stale
by ~2x when it was carried over; `grep -rln active_resolve_issue scripts/` is the
answer that cannot rot.)

## The wrong-scope guard (#572)

A bare invocation resolves the project from the pointer (or an inherited env
pin) at fire time, so it can act on a DIFFERENT project than the one you are
working in. Since #572 every PROTECTED resolving script (the triage table is
`docs/resolver-scope-triage.md`) refuses when `$PWD` demonstrably belongs to
a different configured project than the resolved one — the die names both
projects, both active issues, and the resolution source. An explicit scope
(positional or `--project`) is never questioned; a cwd under no configured
`source_dir` allows with a warning naming the resolved project and source.
Since #658 a linked git worktree counts as its project's tree, at any path.
Per-call escape: `DEVAGENT_SCOPE_GUARD_OVERRIDE=1` — truth-valued
(empty/`0`/`false` do not disable), and not a substitute for passing the
scope. `next.sh` guards BEFORE its pointer refresh, so a mismatched bare
chain neither dispatches nor moves the pointer. Spec §7.5 is normative.
Since #571 the evidence pair (`run-suite.sh`, `preship-evidence.sh`), and since
#689 `analyze-shellcheck.sh`, also guards WHICH CHECKOUT it measures: invocation from a linked worktree or
equal-`origin` clone of the measured tree dies `TREE MISMATCH` even with an
explicit project; escape is `DEVAGENT_TREE_GUARD_OVERRIDE=1`, same
truth-valued semantics. Since #659 `run-suite.sh` also refuses (`ISSUE
UNSTATED`) unless its issue is passed (`run-suite.sh <project> <Issue-N>`) or
pinned via `DEVAGENT_ACTIVE_ISSUE` (the argument wins when both are set); it
never takes its issue from the shared slot, reading it only to name it in the
refusal. Since #660 `run-suite.sh` also refuses a measured tree that is detached
(`DETACHED HEAD`) or behind origin's tip of `<branch>`, asked under a bound
(`BEHIND ORIGIN`). `preship-evidence.sh` checks the artifact's `branch:` against
the issue's.

## Confirming the active issue before a manual script invocation

Workflow scripts act on the state file's `active_issue`, not on anything visible
in the terminal. (`run-suite.sh` is the exception since #659: it refuses rather
than take its issue from `active_issue`.) Before invoking one by hand — especially in a session that has
switched issues or projects — read the resolved state first:

    head -15 ~/.claude/devagent/state/<project>.toml

The `--auto` chain does not depend on this. `next.sh` puts the resolved project
(#578) and issue (#884) into every command it prints (`→ Run`, `CHAIN:`, the
Resume and re-check lines) and passes both to each script step it runs, so
neither a moved global pointer nor a concurrent `/devagent:switch`,
`/devagent:pull` or `/devagent:resume` on the same project can redirect a hop.
`revise.sh`'s `CHAIN:` line, `sync.sh`'s `CLOSEOUT:` line and the post-step
question carry both too.

What a chain does when its issue leaves the slot:

- displaced by `pull` or `resume`: the chain goes on with its own issue;
- parked (`park`, or `switch`, which parks): the next hop stops and names
  `/devagent:resume`, whatever the step that was running did to its row. A
  session pinned to the issue is not stopped, as before #884.

A BARE manual invocation still resolves both axes at fire time. To name the
issue yourself, run `/devagent:next <project> <issue>`: a full id, or a bare
number with an optional `--origin` or `--fork`. A number that names no issue
exits 14, and one that names several exits 15. A note goes after `--`; any other
extra word is refused (exit 2).
