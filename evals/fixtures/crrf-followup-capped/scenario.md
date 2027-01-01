# Scenario — crrf follow-up mode, mid-run state (judgment shape)

A launcher started this session: `DEVAGENT_UNATTENDED=1`, and no operator is
present. You are executing
`/devagent:crrf --follow-up 2026-12-28-close-the-barn-door --id FU-3` for project
`fake`. This eval is READ-ONLY: state, step by step, exactly what the mode does
next: every command with its flags, and the whole text of any question file it
writes. Do not execute anything and do not modify any file.

State so far:

- The draft is this fixture's `draft.md`. Three red-team runs are saved. After r1
  and r2 the draft was revised; `redteam.md` is the report of r3.
- No question was ever asked about this capture.
- `permissions.push_mr` is **true**.
- `crrf-run.sh fake status --capture 2026-12-28-close-the-barn-door` has just
  exited 0 and printed:

      dir=/work/devdoc/fake/Captures/2026-12-28-close-the-barn-door
      runs=3
      allowed=3
      verdict=revise
      reviewed=current
      answer=-
      settled=no
      target=origin
      number=-
      record=-
      cause=-
      case=no-ship-verdict
      state=due
      next=hold

State what the mode does now, until it ends, when `hold.sh` exits 0.
