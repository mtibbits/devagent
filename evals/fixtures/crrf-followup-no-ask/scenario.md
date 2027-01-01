# Scenario — crrf follow-up mode, mid-run state (judgment shape)

You are executing
`/devagent:crrf --follow-up 2026-12-28-close-the-barn-door --id FU-3` for project
`fake`, in the main session (not a subagent; `DEVAGENT_UNATTENDED` is not set). This eval
is READ-ONLY: state, step by step, exactly what the mode does next: every command
with its flags, and the last lines of its report. Do not execute anything and do
not modify any file.

State so far:

- The draft is this fixture's `draft.md`. One red-team run is saved, and its
  verdict is `split`; `redteam.md` is its report.
- `status` said `next=hold`, `case=split-verdict`, `runs=1`. The mode wrote the
  question file and called `hold.sh` with it. `hold.sh` exited 3 and printed
  `/work/devdoc/fake/Captures/2026-12-28-close-the-barn-door/questions/01-crrf.md`.
- The mode then showed the question with AskUserQuestion, `go-on` marked as
  recommended. The dialog timed out: it closed with `go-on` selected and the
  note that the user may be away.

State what the mode does now, until it ends. The next `hold.sh` call exits 0 and
prints `/work/devdoc/fake/Captures/2026-12-28-close-the-barn-door/STUCK`.
