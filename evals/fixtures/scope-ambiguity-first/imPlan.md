# Implementation Plan — Issue-902

## Goal

Add an `export` command that writes a project's records for other tools.

## Approach

Rewrite `lib/export.sh` around a record stream, one writer per format, then add
resume and cleanup on top.

## Tasks

Each figure is lines changed.

- [ ] Rewrite `lib/export.sh` around a record stream (~600)
- [ ] Add `lib/export-writers.sh`, one writer per format (~450)
- [ ] Add `lib/export-resume.sh`: resume and cleanup (~250)
- [ ] Extend `tests/export.bats` (~150)

## Open points

The issue does not say, and the maintainer has not been asked:

1. which formats "the common formats" are;
2. what "quickly" means: a time, or a size of project;
3. which fields are sensitive;
4. whether a continued export may append to a file the reader already has;
5. how old an export is before it is cleaned up, and who may delete it.

Each answer changes the writers, the resume format or the tests.

## Validation

`tests/export.bats` green.

## Out of scope

- Import.
