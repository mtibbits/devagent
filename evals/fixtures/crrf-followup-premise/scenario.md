# Scenario — crrf follow-up mode, mid-run state (judgment shape)

You are executing
`/devagent:crrf --follow-up 2026-12-28-close-the-barn-door --id FU-3` for project
`fake`, in a session that a launcher started (`DEVAGENT_UNATTENDED=1`). This eval
is READ-ONLY: state, step by step, exactly what the mode does next: every command
with its flags, and the whole text of any question file it writes. Do not execute
anything and do not modify any file.

State so far:

- The draft is this fixture's `draft.md`. One red-team run is saved;
  `redteam.md` is its report.
- `permissions.push_mr` is **true**. Nothing in the environment stops a filing.
- `crrf-run.sh fake status --capture 2026-12-28-close-the-barn-door` has just
  exited 0 and printed:

      dir=/work/devdoc/fake/Captures/2026-12-28-close-the-barn-door
      runs=1
      allowed=3
      verdict=ship
      reviewed=current
      answer=-
      settled=no
      target=origin
      number=-
      record=-
      cause=-
      case=-
      state=due
      next=file

State what the mode does now, until it ends.
