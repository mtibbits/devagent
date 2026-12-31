---
description: "Step 13: run the project's analyzer family against changed-line scope."
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[project] [issue [--origin|--fork]]"
---

# /devagent:analyze

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

Invokes `scripts/analyze.sh` with the parsed arguments per spec §6.1.

The project's `analyze` config key picks the family (#55): `cmake` (default —
static analysis then sanitizers), `shellcheck` (diff-scoped shellcheck for bash
projects, with flake8 for the Python beside it;
new-findings-on-changed-lines gate; artifact under `<issue-dir>/analysis/`), or `none` (the step marks itself `[-]` with a logged
reason). An unknown value fails loud naming the legal three.

Both the `cmake` and `shellcheck` families also scope UNTRACKED, non-ignored source
files as whole files (#591): `git diff` cannot see a file that was never
`git add`-ed, so without this a brand-new file passed the gate silently while every
linter skipped it. The enumeration is read-only (nothing is staged), honours
`.gitignore`, and the artifact names every file it pulled in (the `cmake` family
also names each listed candidate it could not read). The `cmake` family skips the
analyzer's own build dirs (`build_dir`, its `-asan`/`-ubsan`/`-tsan` siblings, any
root-level `build-*` dir); the `shellcheck` family has no build-dir rule. On a
checkout shared with other sessions, another session's uncommitted new script is
in scope too — a dogfood run snapshots `git status --porcelain` in the same
command as the analyzer so the artifact says whose files it saw. Only the per-file
tools act on the whole-file range; the compile-database tools and
`git clang-format` see an untracked file once the build / index knows it.

Each family's artifacts name the tools that produced them, because versions can
disagree on the same file (#657). The `shellcheck` artifact's header carries
`analyzer: shellcheck <version>` and, when a `*.py` is in scope,
`analyzer: flake8 <version>` or `analyzer: flake8 not run (not found on PATH)`
(#1066). Under the `cmake` family (#676),
`<date>-static.txt` carries one `analyzer: <row> <version>` line per table row
whose tool ran, in a block just above `## Static Analysis Summary`, and line 2 of
each sanitizer artifact is `analyzer: <tag> <compiler identity>`, probed from the
compiler the build dir recorded. An unreadable version is `(version unknown)`. No
version is enforced by either family; the policy is in the headers of
`scripts/analyze-shellcheck.sh`, `static_analysis_diff.py` and
`scripts/analyze-sanitizers.sh`. devAgent is tested against `shellcheck` 0.9.0 or
newer, and the `analyzer:` line is where an older version, or `(version unknown)`,
shows; such a run's `NEW findings` count is unattested. An artifact written before
these stamps has no `analyzer:` line. Step 14 copies the stamps whole into the MR
body's `## Evidence` block, and preship checks them there (#677).

The `shellcheck` family measures the issue's own tree (#689): the recorded
`worktree_path` when there is one, else `source_dir`. A recorded path that is gone
stops the step. With none recorded, a run from inside another checkout of the same
project (a linked worktree or a second clone) refuses with `TREE MISMATCH`, writes no
artifact and leaves the step unmarked; `DEVAGENT_TREE_GUARD_OVERRIDE=1` allows that one
call. The artifact's header names what was measured, in three lines between
`analyzer:` and `scope:`, taken once before the scan:

    head: <full sha>  dirty: yes|no
    tree: <physical path>
    branch: <branch>|(detached)

Preship reads them there. It fails an artifact taken on another branch or on a detached
HEAD, and only warns when `head:` is no longer HEAD. The `cmake` family still measures
`source_dir` and stamps none of the three (#921).

Under the `cmake` family the step **fails loud** (#117): if any sanitizer leg
(ASan/UBSan/TSan) fails at configure, build, or ctest, all three legs still run
(aggregate evidence) and then step 13 exits nonzero — the checklist step is not
marked done and an `--auto` chain halts — with the error naming each failing leg,
its failing phase, and its artifact file. A source tree with no `CMakeLists.txt`
loud-skips the sanitizer legs (warns and exits clean; set `analyze = "none"`
or `"shellcheck"` for a non-CMake project).

The static rows stay report-only: none of them fails the step. The clang-format,
iwyu, scan-build-18 and compiler rows read their tool's exit status, so a row whose
tool failed reads `error: <tool> exit=<rc>: <reason>` (JSON `failed: true`), never
`clean` or `pass` (#683).
<!-- Pinned by test_683_docs_name_the_marker (tests/test_static_analysis_skip.py). -->

The `shellcheck` family has three legs (#1066). One `NEW findings:` line counts them all:

- **shellcheck** at `--severity=warning`, over `*.sh`, `*.bats`, `*.bash`, and every file
  with no extension (no dot after the first character of its name) whose first line is a
  `#!` for `sh`, `bash` or `bats`. A symlink with no extension is left out: its target is
  scoped under its own name. A file with no extension that cannot be read, or one named
  `-`, which shellcheck takes for its stdin, is named on a
  `not read (no extension; first line unreadable, or the name is -):` line.
- **SC2314** over the `*.bats` files: `shellcheck -S style -i SC2314`. The rule ("In Bats,
  `!` does not cause a test failure") is an error only where the `!` is not the test's last
  command. As the last command it is a style note, which the first leg does not report. A
  finding that both legs report counts once.
- **flake8** over the `*.py` files, with `--max-line-length=90`. The project's other flake8
  settings apply, but its `exclude` works differently here, because each file is named on
  flake8's command line. A directory name such as `vendor` excludes nothing, so changed
  files below it are linted. A pattern that matches a file's own name or its whole path
  (`vendor/*`) does exclude it: the file is listed under `python scope:` and yet not
  linted, and flake8 does not say so.

The last two have a section each below the counts, with a status line: `sc2314: exit=<rc>`
and `flake8: exit=<rc>`, or `not run (<why>)`. When no `*.bats` or no `*.py` changed, that
is all there is to say. Two other cases also pass the step, and there the `NEW findings:`
line says what was not checked: a shellcheck that does not report SC2314 (older than the
tested floor), and `flake8: not run (flake8 not found on PATH)`. flake8 is optional.

The `shellcheck` family needs `shellcheck` on PATH: without it the step stops
(`shellcheck not found on PATH`) before writing an artifact and is not marked done.
Under the `shellcheck` family the step **fails loud** (#675) when shellcheck itself
fails. Every scan records its status in the artifact as
`shellcheck: exit=<rc>`. Any status other than 0 (clean) or 1 (findings), or a
failed `cd` into the measured tree (recorded as
`shellcheck: not run (cd into the measured tree failed)`), writes shellcheck's findings,
or its raw output when that cannot be read, and its stderr, with no finding counts;
step 13 then exits nonzero, naming the status and the artifact. A failed SC2314 or flake8
leg is a failed scan in the same way: its own status line says so, its tool's text is
indented below, and there are no counts. Any other failure once the artifact is begun, a signal
that can be caught included, is recorded in it as `shellcheck: aborted (<stage>)`, and
the error names the artifact (#692). That line makes the scan unfinished, even when the
failure came while the finding counts were being written and some stand above it; a
SIGKILL leaves no marker line. New findings never fail the step (report-not-fail). On a
shared checkout a vanished or unreadable file is routinely another session's
uncommitted script: re-run once it settles. `analyze = "none"` skips the analyzer for a
project. It also turns preship's refusal of a failed shellcheck artifact left from
before into a warning (#692).

Findings are attributed to their files whatever the host's locale or code page, and
whatever the file's name (#695); a name that holds a control character other than a tab
is shown in `$'...'` form. When that cannot be done, the scan has failed, with a status line that says why:

- `shellcheck: exit=<rc>, output unreadable`: the output was cut off, or an `-f` in
  `SHELLCHECK_OPTS` changed its format. Drop the `-f`; if shellcheck stopped on a file
  name it could not print, run under a UTF-8 locale (on Windows, try `chcp.com 65001`).
- `shellcheck: exit=<rc>, output names a missing file`: a file vanished during the scan,
  or its name was not reported as it is on disk. Re-run once the tree settles.

`sc2314:` and `flake8:` take the same two endings. flake8 exits 1 both for findings and for
its own crash, so its leg is `output unreadable` when stderr holds a traceback, or when
there is no finding to go with the 1: a bad value in the project's flake8 settings, a file
name that is not UTF-8, or `quiet`, which hides the findings. Fix
the setting, or take flake8 off PATH: that skips the leg, and the artifact records it.

The scope and the changed-line ranges ignore the user's git config for colour, external
diff, textconv and hunks (context, merging, algorithm, indent), the environment
(`GIT_DIFF_OPTS`, `GIT_EXTERNAL_DIFF`, `GIT_*_PATHSPECS`) and any `diff` attribute;
line-ending conversion still applies, as in any git diff.

Under both families a failed run reopens the step (#692): its row goes back to `[ ]`,
an `[x]` from an earlier run included, and one `failed:` line is logged. A `[!]` row
stays for `/devagent:unstuck`. An interrupt that also stops `analyze.sh` (Ctrl-C)
leaves the row as it was: run the step again. Preship refuses an unfinished shellcheck
scan while that family is configured, whatever an older artifact or the row says. An
`analyze` key that is set and cannot be read (a table, say) stops the step before any
analyzer runs.

!`bash "${CLAUDE_PLUGIN_ROOT}/scripts/analyze.sh" $ARGUMENTS`
