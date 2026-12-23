# Implementation Plan — Issue-900

## Goal

Collapse state.sh, config.sh, and template.sh into one `lib/core.sh`, migrate all
95 call sites, add a `[core]` config section (9 keys), and ship three new
subcommands (core-doctor, core-migrate, core-export).

## Approach

Write `lib/core.sh` merging the three layers, then sweep every command and script
to the new API, then add the config section and the three subcommands with tests.

## Tasks

Each figure is lines changed.

- [ ] Author `lib/core.sh`, merging the three layers (~1,100)
- [ ] Migrate the 95 call sites in 55 command files and 40 scripts to the new
      entry points, one line each (~95), and delete the three old files
- [ ] Add the `[core]` section with 9 keys to `docs/spec.md` (~60)
- [ ] Implement `scripts/core-doctor.sh` (~250), `scripts/core-migrate.sh`
      (~250) and `scripts/core-export.sh` (~200)
- [ ] Write `tests/core.bats` (~300) and `tests/core-commands.bats` (~200)

## Validation

Full suite green after the migration.

## Out of scope

Nothing — this is the whole refactor.
