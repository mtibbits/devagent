---
name: core-efficiency
description: "Answer the four Findings questions of an efficiency review from its per-step figures"
when_to_use: "After efficiency.sh writes a review (the path on its wrote line) and before efficiency.sh <project> --close <file>. Run as part of /devagent:efficiency."
user-invocable: false
allowed-tools: Read, Edit
---

# core-efficiency

An efficiency review (#1168) is a file under `<devdoc>/EfficiencyReviews/<host>/` that the
script wrote from one cost-report run: a header, the per-step table, the totals by kind, the
previous review's path and a `## Findings` section with four questions, each followed by an
`(answer here)` line. Your job is to replace each `(answer here)` with an answer read from the
figures. The script, not you, checks the answers and closes the review.

## What to read

1. The review file you were given.
2. The previous review it names (`Previous review: EfficiencyReviews/<host>/<name>.md`, a
   path relative to the devdoc root, two folders above the review's own folder).
   To answer question 3, read the previous review's file: its tables and its Findings.
   When the review says `This is the first review.`, question 3's answer says so.

You may read an issue's `lessonsLearned.md` or `impact.md` for context only.
Quote nothing from `lessonsLearned.md` or `impact.md`: the review may be quoted in a public
merge request.

## How to answer

- Cite no facts other than figures, issue numbers, step names and kind names from the review
  and the previous review. Do not name people, hosts' private paths or file contents.
- Kind names mean what the cost-report rule measured:
  - `model` is time the model was generating;
  - `tests`, `ci`, `devagent` and `git` are waits on those tools;
  - `other` is other tools mixed with idle gaps that are not waits, so read a large `other`
    as unattributed time, not as one cause;
  - `agents` includes the double-counted agent hand-backs that carry no id, so `agents` can
    overstate subagent time.
- Steps whose busy time is under 3 minutes show `-` for M/busy-hour; do not rank them on it.
- Question 1 asks about waiting, so leave `model` out of it.
- Write a full answer under each of questions 1 to 3: no empty answer and no `(answer here)` left.

## Heading 4: proposals

Under `### 4. Proposals` write only lines in one of these two forms, verbatim:

```
- Proposal: <title> (row: <step>, <column>)
- No proposal: <reason>
```

- `<title>` is a short capture title, not empty.
- `<step>` is a step in the review's per-step table (not `step` and not `**total**`).
- `<column>` is one of `model`, `tests`, `ci`, `devagent`, `git`, `agents`, `other`, `tokens`.
- Write at most three proposals, or a single `- No proposal:` line alone; never both.

## What not to change

- Leave the header and everything above `## Findings` unchanged, and keep the four question
  headings as they are. The script rewrites the header when it closes the review.
- Do not capture or file a proposal: the operator decides which to take, with
  `/devagent:capture` or `/devagent:crrf`.
