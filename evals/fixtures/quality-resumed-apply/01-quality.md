Kind:        question
Step:        10 quality
Reason:      uncommitted changes at quality entry
Last good:   9 implement
Created:     2026-12-01T14:00:00-05:00

## Question

1 uncommitted paths are in the tree at quality's start. Stop, or leave them out?

## Impediment

Implement commits per task, so these are stray edits in /work/toy, or fixes that an interrupted quality run left. Also in this issue's diff: none.

## Options

- `stop` (recommended) Mark quality stuck.
- `leave-out` Quality neither reads nor changes these files. Commit, stash or remove them before commit (step 12): it refuses a dirty tree, but commits a file that is staged or listed in .devagent-scope.

## Evidence

-  M src/a.sh

## How to answer

/devagent:answer toy Issue-7 01 stop
Other options: leave-out

## Answer

Option:      leave-out
Text:        (none)
Answered:    2026-12-01T15:10:00-05:00
By:          operator
Done:        2026-12-01T15:10:00-05:00
Notified:    2026-12-01T15:10:00-05:00
