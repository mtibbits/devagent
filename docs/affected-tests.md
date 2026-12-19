# Affected tests

This page is the one home of the affected-tests rule (#1265). The step prompts that
use it cite this page and do not copy it.

The rule applies to a project whose effective `suite_schedule` is `final-head`, as
`scripts/suite-schedule.sh <project> <Issue-N>` prints it. Under that schedule the
whole suite runs at draftmr (step 14), and again at redmr's final pass (step 16) when
HEAD has moved since the last whole run or that run was red.
Between those runs, each fix runs only its affected tests.

Affected tests are an early check, not the guarantee. Anything they miss is caught by
draftmr's run or by the final run, and the impact step counts how often that happens.

## Which files

- Each fix commit's own changed files: `git diff --name-status <commit>^..<commit>`;
  merge commits are excluded, and a merge-forward's tests wait for the final run.
- In steps 9-11, each task's request uses that task's own files. Only the closing
  request (`executing-plans`' final run, or the plan's Definition of done) uses the
  files of the whole plan.

## Which tests

1. The test files among the changed files.
2. Every bats file and pytest module that names a changed file by path or by
   basename. This includes the command-doc tests that read `.md` files.
3. Every pytest module that imports a changed Python module.
4. For an added, renamed or deleted file: the tests that list its directory with a
   glob, `ls` or `find`. A test that merely mentions the directory does not count;
   most of devagent's bats files mention `scripts/`.

## Shared libraries

A changed shared library also adds the tests of every script that loads it. The
shared libraries are the sourced helpers under `scripts/lib/`, `hooks/lib/`,
`tests/lib/` and `tests/helpers/`.

Find those tests by the library's stem: its file name without `.bash` or `.sh`. Look
for the stem in `source` lines, `.` lines and bats `load` lines. Bats loads a helper
without the `tests/` prefix and without the suffix (`load 'lib/bats-helpers'`), so a
search by path or by full basename finds almost none of them.

A library change never triggers a whole-suite run by itself.

## The empty set

An empty set runs nothing. A doc-only or devdoc-only fix usually has one. Its tests
wait for the next whole run.

## Where they run

Affected tests run in the suite's environment: the same environment that
`commands/review.md` item 6a names for the whole suite (on Windows, the WSL clone).

## Logging

Each request logs one line. With tests:

    affected tests at <sha7>: <test file> [<test file> ...] (<green|red>)

With the empty set:

    affected tests at <sha7>: none (not run)

The completion log line of steps 9-11 carries the same text as a clause, inserted
before `; note:`:

    ; affected tests at <sha7>: <test file> [<test file> ...] (<green|red>); whole suite deferred to draftmr (suite_schedule: final-head)

With the empty set, the clause reads
`; affected tests at <sha7>: none (not run); whole suite deferred to draftmr (suite_schedule: final-head)`.

A red result is a failing test, as it is today. Fix it before the next task (steps
9-11) or before the step's next commit (steps 15 and 16; in a review wave only step 16
commits, #669). It never passes on to the
next step.
