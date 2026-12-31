---
description: File a capture draft as a tracker issue (origin or fork)
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read
argument-hint: "<capture-slug> [origin|fork] | --links-only <capture-slug>"
---

# /devagent:file

Args: `<capture-slug> [origin|fork]` (default: the project's `default_issue_source`; unset, its only configured issue source, else `origin`: the rule `/devagent:pull` uses, #1099)

Or: `--links-only <capture-slug>`. It files nothing: skip the steps below and run
the call under **Retrying links**. When its permission gate is closed, step 2's
rule for `--yes` holds.

If `default_issue_source` is set to anything but `"origin"` or `"fork"`, or
names a source with no `backend`, STOP and report the key —
`/devagent:doctor <project>` names it. Never fall back to `origin`.

## Behavior

1. Validate that `<devdoc>/Captures/<slug>/draft.md` exists.
2. Never file past a check on your own judgment. `file.sh` runs the leak gate
   (below) and says what holds the capture: show the operator every cause and
   its remedy. `--yes` is the operator's choice, made after they have seen the
   causes; without their word, do not pass it.
3. Call:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/file.sh" --slug <slug> --target <origin|fork>
   ```

   The script reads the env var `DEVAGENT_PERMISSION_PUSH_MR` (which
   mirrors config `[project.<name>.permissions].push_mr` once exported),
   defaulting to `false`. When the gate is `false`, the script prints
   the plan and exits **4**; the operator re-invokes with `--yes`
   to confirm. A disk target asks no gate (nothing leaves the machine) and
   records `url = "disk:<N>"` and `repo = "disk"` (#1009); that holds for
   the plugin's own `disk.sh` only. A target filed by the plugin's own `disk.sh`
   skips the leak gate as it skips `push_mr`, and leaves no `gate.log`. (An autonomous caller — `/devagent:crrf` —
   instead treats
   4 as halt-and-report and never passes `--yes`.)

   Exit map (#559 — rc-precise, pinned by `tests/file.bats`): `0` filed ·
   `2` usage/bad `--target` · `3` draft or state problem (e.g. missing
   `draft.md`, already filed (when links are still to be written, the line names
   them and `--links-only`: run that, never `--refile`), stale `.pending`, no H1 title,
   invalid `tiers.toml`, a `## Dependencies` block that cannot be filed,
   an operator question that is not done, backend failure) · `4` `push_mr` gate closed (the plan lists the leak gate's causes) ·
   `leak-held` refused by the leak gate, nothing created (the code is that id's row in
   `trust_exit_table`, `scripts/lib/refusals.sh`; the first line of the refusal
   starts `file.sh: leak-held:`. Without that line the code is the backend's own
   `create` exit, passed through, and an issue may exist) ·
   `9` refused by a trust policy (#713: under a policy in scope the
   policy's `file` gate decides and `--yes` is refused; stop and report). With any policy on the host, in
   scope or not, the backend and repo come from the config of the project
   that owns `DEVAGENT_DEVDOC_DIR`, never from the env below. A native link
   never changes the exit: once the issue exists, the exit is `0`.

   **Leak gate (#968).** Before it calls the tracker, `file.sh` runs three
   checks of `scripts/lib/post-gate.sh` on the draft, all three every time:
   the tracker's owner is the account or is listed in `auto_post_owners`
   (`tracker`); the draft holds no entry of the private-names denylist
   (`names`); `redteam.md` reviewed this very text and has no Blocking finding
   (`review`). A cause left standing refuses the filing: nothing is created, no
   `.pending` is left, and stderr carries

   ```
   file.sh: leak-held: capture <slug> was not filed: <cause>[, <cause>...]
     <cause>: <remedy>
   ```

   Relay those lines and stop. Do not retry until the cause is fixed.

   `--yes` overrides these causes and no other:

   - `review-missing`: no `redteam.md`, or one `redissue` did not stamp.
   - `review-stale`: the draft changed after its review.
   - `review-blocking`: the review has Blocking findings.
   - `unowned`: the account does not own the tracker and no
     `auto_post_owners` entry lists it. A custom backend cannot be listed.
   - `denylist-missing-unrecorded`: this machine has no denylist.

   Every other cause is final (`names-hit`, `denylist-empty`,
   `denylist-missing`, `denylist-moved`, `tracker-unavailable`,
   `no-utf8-locale`, `gate-error`), and under a trust policy in scope every
   cause is, because `--yes` is refused there. In a session marked unattended
   every cause is final too, and `--yes` opens `push_mr` alone.
   `auto_post_owners` is the operator's: relay the `unowned` remedy, and never
   add an owner to it. The denylist is the operator's:
   never edit it, and never run `post-gate.sh record-denylist`
   (`docs/configuration.md` tells the operator how to set it up, and how to
   accept a moved one). For a `names-hit` the gate prints line numbers, never
   the name; do not repeat the name in your report.

   Each run that reaches the gate appends its verdicts, and each cause `--yes`
   overrode, to `Captures/<slug>/gate.log`, which the devDoc commit below takes
   with the capture. At a closed permission gate the plan carries the causes on
   `leak gate:` lines (`leak gate: pass` when there are none), and nothing is
   logged. For a GitHub owner that is not listed, that plan makes two read-only
   tracker lookups.

   **Operator questions (#965).** A capture is filed only when nothing in it
   waits on the operator. When `Captures/<slug>/` has a `STUCK` or a
   `questions` entry, `file.sh` lists the capture's questions before the tier
   check and the gate, with or without `--refile`. One that is not done stops
   the filing: exit 3, nothing created, no `.pending`, and on stderr the
   first line below, then one entry per question (a done record has none):

   ```
   file.sh: capture <slug> has an operator question that is not done; answer it with /devagent:answer <project> --capture <slug>, then file:
     held: capture <slug> question <NN> at <step>: <STUCK path>
       Reason: <reason>
       Answer: /devagent:answer <project> --capture <slug> <NN> <option-id>
     open question: capture <slug> <NN> at <step>: <record path>
     unfinished answer: capture <slug> <NN> at <step>: <path>
       Finish: /devagent:answer <project> --capture <slug> <NN> --finish
     unreadable question: capture <slug> <NN>: <path>
   ```

   - A held question whose answer was started and not finished prints the
     `Finish:` line in place of `Answer:`.
   - A `STUCK` that is no readable question (no `Kind:` line, a damaged one,
     no permission to read it) stops the filing too, as
     `unreadable question: capture <slug> --: <STUCK path>`. The first line
     still says "answer it", but no answer clears such a file: repair it or
     remove it.
   - `<project>` on the first line is the project that owns
     `DEVAGENT_DEVDOC_DIR`; when no single project does, it is printed as
     `<project>`, and a held question's `Answer:` line still names the
     project that asked.

   A `questions` entry that cannot be listed stops the filing the same way
   (exit 3, nothing created), with one line:

   ```
   file.sh: cannot list the questions of <capture dir>; check its permissions, then file again; nothing was filed
   ```

   Relay the lines and stop. Only the operator answers
   (`/devagent:answer <project> --capture <slug>`); then file again.

   **Dependencies block (#1105).** After the question and tier checks and before
   the permission gate, `file.sh` reads the draft's `## Dependencies` block, for
   every target and with or without `--yes` or `--refile`. `Blocked by:` takes
   `none` or a comma-separated list of `#12`, `owner/repo#12`, an issue URL, a
   Jira key or `disk:12`; the optional `Not blocking:` takes the same forms, each
   with a reason in parentheses. Only the exact heading `## Dependencies` is
   read: under any other spelling the draft has no block.

   A block that still holds the template's placeholder, or that is malformed,
   stops the filing: exit 3, nothing created, no `.pending`, with the reader's
   line and what to do:

   ```
   deps-block: line <n>: <what is wrong>
   file.sh: capture <slug> was not filed: correct the ## Dependencies block in draft.md, then run /devagent:redissue <slug>
   ```

   A `capture:<slug>` entry stops it too (until #1391); its first line is
   `file.sh: draft.md line <n>: a capture: reference cannot be filed yet; name the sibling in prose, or its issue once it is filed`.
   When the reader itself fails, the one line is
   `file.sh: cannot check the ## Dependencies block (deps-block.py exit <rc>); nothing was filed`.
   Relay the lines and stop.

   A draft with no block, an epic's included, is filed, with
   `file.sh: warning: draft.md has no ## Dependencies block, so the issue will state no dependencies`
   on stderr. To check a draft without filing it:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/deps.sh" check --slug <slug>
   ```

   **Native blocked-by links (#1390).** On GitHub and disk, `file.sh` writes each
   `Blocked by:` entry that names an issue of the repo filed to as a native link of
   the new issue. On GitHub it first reads the account's permission on the repo,
   once, and needs `TRIAGE` or above; with less, or when the read fails, one
   `file.sh: links: …` line says so and every entry stays as text. With any trust
   policy on the host, and on GitLab, JIRA and a custom backend, every entry
   stays as text too.

   The body is rendered from `draft.md`, which never changes: entries with no link
   are filed as `Blocked by (not linked): …`, and `Not blocking:` lines move under
   `## Related`. At a closed permission gate the plan names the links on a
   `links:` line. After the URL, each link prints one line that starts
   `file.sh: link #<N>:`, and `filed.toml` keeps its state under `[blocked_by]`:

   - `pending`: not tried yet; a stopped run leaves it.
   - `linked`: the tracker holds it.
   - `failed (exit <n>)`: the call failed. Retry it with `--links-only` (below).
     Some causes last: the blocker does not exist, the login is no longer valid,
     or the entry is the issue's own number. When a link fails a second time in
     the same way, report it to the operator and stop; do not loop.
     Its entry stays `failed`, so each `--links-only` exits 3 until the
     dependency is settled by hand: add the text to the issue, then delete the
     entry's line under `[blocked_by]` in `filed.toml`.
   - `refused (permission denied)` and `refused (unsupported)`: final. The line
     gives the text to add to the issue by hand.

   **Tier proposal (#1101).** When `Captures/<slug>/tiers.toml` exists
   (capture's *Propose model tiers* step writes it):
   - `file.sh` validates it before the gate; an invalid one exits 3 with
     nothing created.
   - It compares each proposed class with the class tier of the project that
     owns `DEVAGENT_DEVDOC_DIR` (or the trust policy's project), never
     `DEVAGENT_PROJECT`: `step_models.<class>`, else `default`; per-step keys
     never count. Only a departure becomes a label, `tier:impl-<token>` or
     `tier:check-<token>`, and the gate plan lists it on a `labels:` line.
   - After the gate, github, gitlab and any custom backend are asked
     `state-exists <repo> <label>`: 0 passes it as `--label`, 4 is missing,
     anything else is a failed lookup. A custom backend must answer that for
     labels, or exit non-0/4. jira and disk take the label unchecked.
   - After filing it prints one `file.sh: tier <class>=<token>: <outcome>`
     line per proposed class on stderr. A missing label is left off and its
     create command printed (`gh label create <label> --repo <repo>`, or
     `glab label create --name <label> --repo <repo>`; on self-hosted GitLab
     set `GITLAB_HOST`, as `--repo` is host-relative). `file.sh` never creates
     a label (#87): create it, then add it to the issue before its first pull.
   - Until #1042, GitHub's lookup is fuzzy: a missing label reads
     `label missing` when a similar label exists and
     `lookup failed; state-exists exit 1` when none does (usually: no
     similar label). Both leave the label off. GitHub's check ignores case
     but pull reads `tier:` labels case-sensitively, so keep them lowercase.
   - To override after filing, replace the label; never add a second:
     two same-class labels make `pull.sh` die.
   - Known gap: a labelled class's per-issue marker line overrides that
     class's `step_models.<N>` pins; the other class keeps them.

   **devDoc commit (#1055).** With `commit_devdoc = true` (from
   `[project.<owner>.permissions]` of the project that owns
   `DEVAGENT_DEVDOC_DIR`, or the policy's value under a trust policy) and the
   devDoc in git, `file.sh` commits `Captures/<slug>/` alone, `filed.toml`
   included, after the URL is printed and the last link is tried: subject `devdoc: file <slug> as
   <repo>#<issue_num>`, as `devagent <devagent@local>`, under the devDoc
   lock. No owner, the gate off, or a devDoc outside git means no commit and
   no lock. The commit is best effort: a failure (lock busy for 10 s,
   mid-merge, detached HEAD, a failed `git status`, add or commit; an
   `index.lock` another git process holds is waited out first, for up to 3 s
   by default, spec §3.3) prints one
   `file.sh: WARNING: devdoc commit of <dir> skipped - <reason>; <remedy>`
   line on stderr and the exit stays `0`, because the issue is filed.

   **Retrying links (#1390).** To write the links that `filed.toml` still holds
   as `pending` or `failed`:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/file.sh" --links-only --slug <slug>
   ```

   It takes no `--target` and no `--refile`, never opens `draft.md`, and prints
   nothing on stdout. The issue, its tracker and the numbers come from
   `filed.toml`; the gate is `push_mr` or `--yes`, asked only when a link is left
   to write, and not at all for the plugin's own `disk.sh`. Its exits: `0` every
   link is written, or none was left · `2` usage · `3` no `filed.toml`, one that
   cannot be read, no disk folder to be found in the config, or a link that failed again ·
   `4` the gate is closed (the plan names the issue and its links) · `9` any trust
   policy on the host. A `refused` link is never retried: relay its line, which
   names the text to add to the issue by hand.

   Known limit: `filed.toml` never names a disk folder, so a disk filing that took
   its folder from an exported `DEVAGENT_REPO_ORIGIN` or `DEVAGENT_REPO_FORK` is
   retried in the folder the config names for that target.

4. On success, print the returned URL, relay every `file.sh: tier …`,
   `file.sh: link …` and `file.sh: links: …` stderr line and any
   `devdoc commit … skipped` warning with it (the warning's
   remedy is the hand commit), and remind the operator that
   `Captures/<slug>/filed.toml` now records the issue number.

## Targets

- `origin` — the upstream tracker repo (from
  `[project.<name>.issue_source].repo`)
- `fork` — the personal/fork tracker repo (from
  `[project.<name>.issue_source_fork].repo`)

Forks vs origins matter when working on a project where some issues
are filed to your fork (private, scratch, exploratory) and others to
the upstream organization.

## Env contract

Same as `/devagent:capture` (see its derivation table), plus the
backend env vars `file.sh` consumes:

- `DEVAGENT_PERMISSION_PUSH_MR` — the push gate (default `false`);
  mirrors config `[project.<name>.permissions].push_mr`.
- the tracker backend/repo vars from `[project.<name>.issue_source]`
  (and `issue_source_fork` for `--target fork`). With a trust policy on the
  host these vars are overwritten from config, never read (#713). With no
  policy and `DEVAGENT_ISSUE_BACKEND` unset, the backend comes from the config
  of the project that owns `DEVAGENT_DEVDOC_DIR`, and each repo var and the
  backend dir left unset is filled from it too; an exported value wins (#1009).
- `DEVAGENT_PROJECT` names the leak gate's project when no single project owns
  `DEVAGENT_DEVDOC_DIR`; `file.sh` reads it for nothing else. With neither, the
  gate cannot run and the capture is not filed (`gate-error`, `no-project`).
- No env var carries `commit_devdoc`: `file.sh` reads it from config (or the
  trust policy) itself (#1055).

## Non-goals

- Does not transition issue state. That's `issue_workflow` hooks in
  the workflow family.
- Does not create the MR. That's `/devagent:ship`.
