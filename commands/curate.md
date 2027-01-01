---
description: Draft a smaller version of one private pothole layer for the operator to approve
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit
argument-hint: "<project> --layer project|workflow [--triggers <N>] [--bytes <N>]"
disable-model-invocation: true
---

# /devagent:curate

**Usage:** `/devagent:curate <project> --layer project|workflow [--triggers <N>] [--bytes <N>]`

Drafts a curation (#1360): entries of one private pothole layer to merge, shorten or drop, so
that what the readers load comes down to a target size. The target is the numbers given; a
number left out is the layer's own ceiling from `config.toml`, when it has one. The draft
changes nothing. Only the operator applies it, with the command that `draft.md` shows.

A draft is a folder, `<devdoc>/PotholeCurations/<date>-<layer>-<NN>/`. It quotes the register,
so it stays in the private devDoc, and cleanup lists it as uncommitted until it is applied or
`devdoc-commit-target.sh` (#1388) commits it. Either way it can still be applied or declined.
To decline a draft, the operator deletes its folder.

## Workflow

1. Start the draft:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/curate-potholes.sh" start $ARGUMENTS
   ```

   It prints the layer's file, its size against the target, the draft's id and its pages.
2. Read every page, `entries-01.md` to the last, each to its `PAGE <i>/<K>` line. Judge no
   entry before you have read all of them: the entries that teach one lesson can stand pages
   apart.
3. Write `proposals.md` in the draft's folder, in the form below.
4. Go through every merge and every shorten once more, before the check: put each old entry
   beside its `new:` line and look for every trigger and every remedy of the old one. Put back
   what is missing, or list it in a `dropped:` line. `check` cannot find this: it sees a lost
   citation, not a lost lesson.
5. Check it, with the project and the draft id that step 1 printed:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/curate-potholes.sh" check <project> <draft-id>
   ```

   On exit 1, mend what it names in `proposals.md` and check again, after step 4 for
   every proposal you changed. Never edit another file of the folder.
6. Show the operator the path of `draft.md`, the sizes before and after, whether the target
   was reached, and the apply command, as `check` printed them. Then stop: never run
   `curate-potholes.sh apply`, and never take another instruction for an approval.

## What to propose

In this order:

1. **Merge** entries that teach one lesson. The new line must still tell a reader when it
   applies and what to do.
2. **Shorten** an entry that says its lesson in too many words. Keep the trigger and the
   remedy; the story of how it was found can go.
3. **Drop** a lesson that can no longer do its work: the tool, file or behaviour is gone, or a
   check now makes the mistake impossible.

Stop short of the target rather than drop a lesson worth keeping, and say so in a `stopped:`
line. Nobody can see from a citation that a lesson's words were lost, so leave none out
silently: list it in a `dropped:` line with its reason.

## The form of `proposals.md`

Entries are named by the ids on the pages. A page looks like this:

```text
## Bash exit status
[E1.92] - A pipe returns the exit code of its last stage, so an earlier failure is lost (Issue-12).
[E2.87] - Without `set -o pipefail` a failed stage in a pipe goes unseen (Issue-31; Issue-40).
[E3.132] - A `grep` with no match exits 1, which `set -e` takes for a failure, and `wc` in old busybox pads its number (Issue-18; Issue-22).

## Test output
[E4.65] - The old test runner printed `ok` for a skipped test (Issue-7).
[E5.130] - A test that reads the clock fails near midnight, so give it a fixed time instead of the real one, in every such test (Issue-9).
```

and proposals on it like this:

```text
stopped: each entry that is left still prevents a mistake someone can make

## 1 merge
entry: E1.92
entry: E2.87
new: - Set `pipefail`: without it a pipe returns only its last stage's exit code (Issue-12; Issue-31; Issue-40).
reason: both entries teach the same rule

## 2 shorten
entry: E3.132
new: - A `grep` with no match exits 1, and `set -e` takes that for a failure (Issue-18).
dropped: Issue-22 | `wc` in old busybox pads its number | that busybox is no longer supported
reason: one of its two lessons is out of date

## 3 shorten
entry: E5.130
new: - A test that reads the clock fails near midnight; give it a fixed time (Issue-9).
reason: the same lesson in fewer words

## 4 drop
entry: E4.65
reason: the old runner is gone
```

- Number the blocks from 1. Every value stands on one line.
- `stopped:` is for a draft that misses its target, and stands before the first block.
- A merge takes two or more `entry:` lines; a shorten and a drop take one. A merge and a
  shorten take one `new:` line, a drop none. Each takes one `reason:`.
- An entry is in one proposal at most. Copies of another layer's entry, and retired or dropped
  lines, have no id and stay as they are.
- Type every citation yourself. Each one of the old entries must be in `new:` or in a
  `dropped:` line of that proposal, and none may be new.
- `dropped:` gives one lesson taken out of an entry that stays: its citations, its own words
  copied from that entry (` … ` may stand for a gap), and why. ` | ` separates the three, and
  the why may not hold ` | `.
- A drop's reason and a `dropped:` line's why go into the file, so they hold neither `)` nor
  `Issue-`.
- In the shared (`workflow`) layer, `new:` lines and those reasons may name neither the project
  nor one of its `potholes_domain_nouns`.

## Exits

| Exit | Meaning | What to do |
|---|---|---|
| 0 | done | go on with the next step |
| 1 | refused or failed; the layer is unchanged | `start`: show the message and stop. `check`: mend `proposals.md` and check again |
| 2 | the arguments are wrong | show the usage line and stop |
| 9, 10 | a trust refusal | show the message and stop |
