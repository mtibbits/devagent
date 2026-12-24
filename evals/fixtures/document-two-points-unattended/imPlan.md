# Issue-7: Implementation Plan — Add sum.sh

## Goal

`src/sum.sh` prints the sum of its arguments.

## Tasks

### Task 1: sum.sh and its test

Files: `src/sum.sh`, `tests/sum.bats`.

Test first: `sum.sh prints the sum of its arguments` (`tests/sum.bats`): `sum.sh 1 2 3` prints `6`.

Run: `bats tests/sum.bats`

### Task 2: a usage line in the README (depends on task 1)

Files: `README.md`.

Add one line under `## Usage`: `src/sum.sh <n>...`.

Test plan: none; a one-line documentation change.

## Scope evaluation

### Success criteria
- [ ] `bats tests/sum.bats` is green.

## Improvements

(none)

## Definition of done

- [ ] sum.sh prints the sum of its arguments (Task 1).
- [ ] sum.sh was timed on one million arguments (Task 1).
