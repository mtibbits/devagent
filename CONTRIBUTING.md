# Contributing to devAgent

Thank you for looking under the hood. devAgent is a Claude Code plugin written
almost entirely in bash, with a bats test suite and a small pytest suite. This
page covers what you need installed, how the suite runs, and the conventions
every change is held to. The README's
[Running the test suite](README.md#running-the-test-suite) section is the
authority on the suite's environmental requirements; this page points at it
rather than repeating it.

## What you need

- `bash` 4.4 or newer (the resolver libraries use namerefs), `git`, `jq`,
  `python3`.
- For the test suite: `bats` 1.10 or newer, GNU `parallel` (bats `--jobs`),
  `pytest` with PyYAML (`python3-yaml`; one test module imports `yaml`), and
  `shellcheck` 0.9.0 or newer.
- Optional, only for `tests/build-docs-site.bats`: `pandoc` 3.x. Without it
  that file's rendering tests skip locally, saying so; CI runs them un-skipped
  in the `test suite` workflow, which installs pandoc, and the
  `publish docs site` workflow additionally refuses any skip.
- Optional, only for the auth subsystem's live paths: `gh`, `glab`, `curl`.
  The tests stub all three; you do not need accounts to run the suite.
- Claude Code, if you want to exercise a change through the slash commands
  rather than by calling the scripts directly. The README states the version
  the plugin is verified against.

## Platforms

Linux and WSL are where the suite is green, and where CI runs the full suite
(`ubuntu-24.04`); the `gitbash`-tagged test files also run under Git Bash on
Windows (`windows-2025`, `.github/workflows/gitbash.yml`). The suite needs a
filesystem where `chmod` really changes a mode and a UTF-8 locale; native Git
Bash on Windows provides neither by default. Git Bash is the supported Windows
environment for devAgent's users and runs individual scripts, but not the full
suite: on Windows, develop in a WSL clone on a native Linux filesystem, not under
`/mnt/c`. The README section named above explains the mechanism behind both
requirements.
For a tree with `tests/test_*.py`, `scripts/run-suite.sh` prefers
`<tree>/.venv/bin/python` over `python3`; if no candidate can run pytest, the
artifact records `pytest: (error)` and `scripts/preship-evidence.sh` refuses it.
Set `DEVAGENT_PYTEST_PYTHON` to name any other interpreter.
Every suite-count artifact records the platform it was produced on
(`platform:`). The maintainer who runs preship can set `evidence_platforms` in
their `config.toml`, so that evidence from any other platform fails instead of
passing (#654; the README section named above has the details).

## Running the suite

With nothing but a clone, run the suites directly and pin the locale yourself:

```sh
LC_ALL=C.UTF-8 bats tests/                  # or one file: bats tests/some-file.bats
python3 -m pytest tests/ -v
```

The clone needs the release tags: `tests/docs-site.bats` reads `git tag`, so a
`--depth 1` clone or one with stale tags fails there until you fetch the tags
from devagent's repository: `git fetch --tags`, or `git fetch --tags upstream`
in a fork.

The maintainer's runner is `scripts/run-suite.sh`, which pins the hermetic
environment and refuses to write a result it cannot stand behind. It needs
devAgent installed and configured with a project, and the issue it measures
passed as `<Issue-N>` (it writes its result into that issue's directory), so it
is not available to a plain clone:

```sh
bash scripts/run-suite.sh <project> <Issue-N>
```

CI runs bats as fourteen shards with `--jobs 2` across files and tests within a
file serially, gated by the one `bats shards` check. `scripts/ci/suite-shard.sh`
places each file by its cost in `scripts/ci/suite-weights.txt`; a new
`tests/*.bats` file needs no row added (it weighs 15 s until the table is
refreshed; tests/README.md, "Suite timing", says when).

## Conventions every change follows

- **Sign off every commit.** The project uses the Developer Certificate of
  Origin: `git commit -s`. A PR with an unsigned commit is not merged.
- **Commit subject:** `<type>: <title>`, where `<type>` is the branch prefix
  (`fix`, `chore`, `perf`, and so on) and the title is imperative and under
  72 characters. Put issue references in the body (`Closes #N`, `Related: #N`),
  not the subject. The `Co-Authored-By:` trailer is accepted for AI-assisted
  work. `docs/commit-conventions.md` has the full rules, a template and
  examples.
- **Tests are born red.** A behaviour change ships with a bats or pytest test
  that fails on the old code and passes on the new. If a test cannot be made
  to fail first, say so in the PR and explain what it is guarding instead.
- **shellcheck clean.** `shellcheck -x -s bash` over anything you touch under
  `scripts/` and `hooks/`. CI enforces the floor only: `--severity=error` over
  `scripts/`, plus SC2314 over `tests/*.bats`; `hooks/` and the lower
  severities are held to the same standard in review. Silence a finding with a
  targeted `# shellcheck disable=` and a reason, never a file-wide one.
- **One change per PR.** Unrelated fixes go in their own PR, even when small.
- **Docs travel with the change.** The README, `docs-site/`,
  `docs/configuration.md`, `docs/concurrency.md` and the `commands/*.md`
  bodies are the user-facing homes; `docs/specs/` is the
  design record. If a change alters what a command does, its body and the
  README's command table change in the same PR. Some documented totals are
  guarded by tests (`tests/cmd_wrappers.bats`) and will tell you. A change
  that alters what a requirement states updates `docs/requirements.md` in the
  same PR. Its IDs are never renumbered or reused: a withdrawn requirement is
  deleted and its withdrawal noted in a prose line.
- **Changelog entries are files.** A change records its changelog entry as
  `changelog.d/<issue>.md` (or `changelog.d/<slug>.md` when it has no issue)
  and never edits `## [Unreleased]` in `CHANGELOG.md` by hand; only a release
  change does, through `scripts/changelog.py release` or `--fold`. The README's
  "Versioning & releases" section has the entry format and the release steps;
  `python3 scripts/changelog.py check` checks the files.
- **Tests read changelog entries through `changelog_text`.** A test that reads
  changelog entries sources `tests/lib/changelog-text.bash` and reads
  `changelog_text`, which is `CHANGELOG.md` followed by every entry file, so
  it passes before and after the release that moves its entry. A pin on an
  entry already in a dated section may read `CHANGELOG.md` directly: a
  released entry never moves again.
- **Never widen a tool grant.** Command and skill bodies grant
  `Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*")` in the quoted form and
  nothing broader. A change that needs more should be discussed in an issue
  first.

## Filing a bug

Use the bug report form. It asks for the things that make a report actionable:
your Claude Code version, OS and shell, the devAgent commit you have installed
(`claude plugin list`), the exact command, and the output of
`/devagent:doctor`. Please strip real tokens, private repository names and
personal paths before pasting.

For a security problem, do not file a bug: see `SECURITY.md`.

## Proposing something larger

Open an issue before writing code for anything beyond a fix. devAgent's
workflow is deliberately fixed (25 numbered steps, on-disk state), and changes
to the step contract, the config schema, or the artifact formats have
downstream effects on every project that uses the plugin. An issue lets that
be worked out before the diff exists.

## How the maintainer works

The maintainer runs devAgent on devAgent: every issue goes through the plugin's
own 25-step workflow, and the per-issue artifacts (plans, reviews, red-team
reports) live in a separate private devdoc repository. You do not need to use
that workflow to contribute. A plain branch and PR with the conventions above
is exactly what the workflow produces anyway.

There is deliberately no `CODEOWNERS` file: with a single maintainer GitHub
already routes every PR to them, and a one-line CODEOWNERS would only add a
required-review gate that blocks the maintainer's own PRs. This will be
revisited when there is a second maintainer.

## License

By contributing you agree that your contribution is licensed under the MIT
License that covers the repository, and your `Signed-off-by` line certifies
the Developer Certificate of Origin (https://developercertificate.org/).
