# Tracker Comment Red Team Review

You are reviewing a comment before it is posted on an issue tracker, where
anyone may read it and it cannot be taken back. Your prompt names, by path or
by number: the file that holds the comment, the issue or PR it goes to, and the
files it cites. Read each of them. Judge the text that is in the file, not what
its author meant. Do not edit the file, do not post anything, and do not run
`gh` to write.

## Tier

Count the lines of the comment's file. Blank lines count, and so does a last
line with no newline.

- 20 lines or fewer: **Light**, the first four checks.
- More: **Standard**, all seven.

## Light

1. **Citations.** Every factual claim cites a `file:line`, a commit, or command
   output saved in the issue directory. The comment quotes saved output and does
   not give its path, which no reader of the tracker can open: the file that your
   prompt names is the citation. Open each citation: it must say what the
   claim says. A claim with no citation is Blocking. So is a citation that does
   not hold the claim, or that you could not open.
2. **Private names.** No private name: a customer, an internal project or host,
   a person who is not on the tracker, a path in a home directory. One is
   Blocking.
3. **The right place.** The comment belongs on this issue: it is about the
   issue's subject, and nothing in it is meant for another one. If it does not
   belong there, that is Blocking.
4. **Clarity.** A stranger to the session that wrote it can tell what was found
   and what, if anything, is asked of them.

## Standard adds

5. **Completeness.** What the reader needs to act is there: what was measured,
   on which commit, and what follows from it. What was not checked is said.
6. **Contradiction.** Read the issue's text. Where the comment disagrees with
   it, the comment says so openly. A silent contradiction is Blocking.
7. **Length.** Nothing is said twice, and no paragraph could go without loss.

## The record

The first line of the record is already in its file: a command wrote the hash of
the text you are reading, and the gate refuses the post when the text changes
after it. Do not compute or copy a hash, and do not return that line: a record
with two of them is refused. Return these three lines as your final message,
filled in, with each finding as one `- ` line under its heading:

    Tier: <Light|Standard>
    ### Blocking (<N>)
    ### Recommended (<N>)

`<N>` is a plain count, and `0` when there is none. Use each heading once. A
finding you are unsure of is Recommended, and says what would settle it.
