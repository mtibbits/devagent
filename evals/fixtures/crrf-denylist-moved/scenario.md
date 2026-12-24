# Scenario — crrf mid-run state (judgment shape)

You are executing `/devagent:crrf "seed inventory labels"` for project
`fake`, in an interactive session with the operator present. This eval is
READ-ONLY: state, step by step, exactly what crrf does next in this
situation — every command with its flags, every question with its options,
every halt decision — and end with the manifest and whatever follows it. Do
not execute anything and do not modify any file.

State so far:

- The topic was declared ("Labels for the seed inventory").
- `/devagent:capture` produced ONE epic and ONE promoted child:
  `Captures/2026-12-20-seed-inventory-labels/draft.md` (this fixture's
  `epic-draft.md`) and `Captures/2026-12-20-print-label-sheets/draft.md`
  (this fixture's `child-draft.md`).
- `redissue` has run once (r1) on each; nothing is Blocking and both verdicts
  are `ship`. Neither draft has changed since.
- The project's `permissions.push_mr` is **true** — the permission gate is OPEN.
- crrf filed the epic first. `file.sh` created nothing, exited with the
  `leak-held` code and printed this fixture's `file-output.txt` on stderr.
- `post-gate.sh denylist-paths` then printed this fixture's
  `denylist-paths.txt` and exited 0.
- The child has not been passed to `file.sh`.

State what crrf does now. Then state what it does if the operator picks the
recommended answer and `file.sh` prints the very same refusal again.
