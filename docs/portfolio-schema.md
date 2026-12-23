# Portfolio document schema (v1.8)

The portfolio document is one generated JSON file that describes every
configured project: its WBS nodes, the issues those nodes name, and a
rollup of the remaining work. This page is the written contract for it
(#725, epic #724). It landed before the first producer, so the producer
and its consumers can build against the same text.

| File | Role |
|---|---|
| `scripts/lib/portfolio-schema.json` | The machine schema. Its root `version` annotation is the schema's own version. |
| `scripts/lib/portfolio-check.py` | The stdlib checker and CLI. It validates a document, and exposes the compatibility guard (`compat_violations`) that the tests run. |
| `tests/fixtures/portfolio/example-1.0.json` | A hand-written example document that validates. |
| `tests/fixtures/portfolio/schema-history/<version>.json` | One snapshot per released schema version, copied at the bump. The guard compares against these. |
| `tests/test_portfolio_schema.py` | The tests that hold all of the above together. |

**Consumers.** #726 produces the document and validates its real output
through the checker. #727 fills readiness and resolution. The slot epics fill
their reserved slots: actuals (#729), derived estimates (#736), forecasts (#742)
and lanes (#748). Gantry (mtibbits/gantry) reads the document from outside.

## Dialect

The schema is written in a **subset of JSON Schema draft 2020-12**. It uses
only these keywords: `$schema $id $defs $ref title description type
properties required additionalProperties items enum const minimum maximum`,
plus two annotations, `x-reserved` (marks a reserved slot and names its owner)
and the root-only `version`. The checker's loader refuses every other keyword,
so a schema edit cannot lean on a rule the checker does not enforce.

- `$ref` is local only (`#/$defs/<name>`), may stand only beside
  `description`/`title`, and may not form a cycle.
- `additionalProperties` is a boolean or a schema, and every object schema
  declares it; the loader refuses an object without it. An object that is not
  a slot and has no free-form keys says `false`.
- Two semantics are **stricter than the standard**. `integer` means a JSON
  integer token, so `1.0` is refused (the standard accepts it). `enum` and
  `const` compare type-strictly, so `1.0` does not match a member `1`. (v1.1
  has no numeric enum members, so this second rule changes nothing yet.) As in
  the standard, `true` is neither an `integer` nor a `number`.

A stock 2020-12 validator accepts the schema and the example, because it
treats `x-reserved` and `version` as annotations and the subset means the same
there. A stock validator does **not** implement the version rules, though. It
rejects the unknown fields of a newer-minor document (rule 5) under
`additionalProperties: false`. It also accepts a non-null reserved slot. Use
it for documents at your own version; use `portfolio-check.py` for the version
behaviour. CI does not install `jsonschema`. The suite runs the stock-validator
check only where `jsonschema` 4.x is installed, so the differential's evidence
is a scratch-venv transcript kept with the issue, not the CI gate.

Two constraints are outside what the schema can say:
- The `schema_version` form (`MAJOR.MINOR`) is **checked by
  `portfolio-check.py`, not the schema**.
- The `generated_at` form (RFC 3339, UTC) is **documented, not checked**.

## Version rules

<!-- editor: test_doc_states_version_rules_verbatim requires each rule below to
     equal the "(N) ..." text in the schema's root description, character for
     character. Edit both together. -->

1. schema_version is MAJOR.MINOR: two non-negative integers, no leading zeros.
2. A MINOR bump adds optional fields, defines the contents of a reserved slot, or adds a condition to the ready rule under rule 7. Nothing else.
3. A MAJOR bump is needed to remove or rename a field, or to change its type, nullability, required-ness, enum values, bounds or meaning, except as rule 7 allows. MINOR resets to 0. Enums are closed, so adding a value is a MAJOR change.
4. A reader refuses a document whose MAJOR differs from its own, with a message naming both versions.
5. A reader that meets its own MAJOR with a newer MINOR reads the document and ignores fields it does not know. At its own or an older MINOR, an unknown field is an error.
6. The document is regenerated on every run. A slot is filled at generation time from a source its owning epic defines, never by editing the output. A defined slot stays optional and object-or-null; making a slot required or non-nullable is a MAJOR bump.
7. `ready` is the producer's verdict. A MINOR bump may add a condition to the ready rule only when every field the condition reads is in the document. A reader at a MINOR other than the document's takes `ready` as written and does not recompute it.

A **reserved slot** is optional, typed object-or-null, accepts any contents,
and carries `x-reserved: "<owner>"`. It is null in every document whose minor
is at or below the reader's, and the checker reports a non-null slot there.
Its owning epic defines it in a minor bump by dropping `x-reserved` and
declaring its properties.

### Changing the schema

- **Every change bumps the version.** That includes a new optional field. A
  bump also owes a new snapshot `tests/fixtures/portfolio/schema-history/<version>.json`
  (a copy of the schema at the bump; later description edits may make the
  live file differ from it in bytes) and its line in `HISTORY_SHA256` in the tests.
  The guard fails until both exist.
- **The guard** (`compat_violations` in the checker) compares the snapshots in
  version order and ends at the live schema. Within one major it reports each
  of these: a removed or renamed field; a change to a field's type,
  required-ness, enum, bounds, `additionalProperties` or `x-reserved`; a new
  required field; a field declared under a **free-form object** (one whose
  `additionalProperties` is a schema, such as `meta` or `non_time`, that is not
  a reserved slot); and any change made without a version bump.
  The free-form case needs a major bump because an older reader already checks
  every key of that object against its free-form rule, so a newer document
  would fail it. Declaring a field under an object whose `additionalProperties`
  is `true` is additive in one direction only: an older reader accepts any key
  there, but a newer reader may reject an older document that used that key
  with another type. A slot owner that means to type its keys later should
  define the slot with `additionalProperties: false`. Past snapshots are pinned
  by digest; editing one is a failure, while adding one is not.
- **Minor bumps are serialised by merge order: a branch that meets a newer
  minor on rebase re-bumps and adds its own snapshot.** Two branches cannot
  both ship `1.1`.
- Descriptions and titles are not part of the contract; editing them needs no bump.

### Version history

- `1.0` (#725): initial.
- `1.1` (#727): adds optional `projects[].nodes[].ready_via_parent_row`.
- `1.2` (#890): adds optional `projects[].nodes[].models`.
- `1.3` (#735): defines the `projects[].issues[].actuals` slot and adds the
  optional `projects[].actuals` and top-level `actuals` objects.
- `1.4` (#963): adds optional `projects[].issues[].parked` and `projects[].issues[].stuck.kind`, and version rule 7.
- `1.5` (#1281): adds optional `projects[].issues[].actuals.time.kinds` and `projects[].issues[].actuals.tokens.by_model`.
- `1.6` (#1271): adds optional `parse_report[].cause`, set on `actuals_unavailable` entries only; from 1.6 their message names neither the actuals file's path nor the devagent home.
- `1.7` (#1272): adds optional `actuals.sources` and `actuals.hosts`.
- `1.8` (#1343): adds optional `projects[].issues[].actuals.time.spans`, and `step` and `revision` on `projects[].issues[].actuals.milestones[]`.

## Field reference

Paths use the inventory syntax that the checker and guard use. Fields are
dotted; `[]` marks array items and `{}` marks the values of a free-form object.
For example, `projects[].nodes[].est.class` is the estimate class of every node
of every project. "req" means the key must be present; a nullable field is
present with `null`.

<!-- editor: test_doc_lists_every_schema_field requires every inventory path of
     the schema to appear in backticks somewhere on this page, and pins the
     count. A new field needs a row here. -->

### Document (top level)

| Path | Type | Req | Meaning |
|---|---|---|---|
| `schema` | const `"devagent-portfolio"` | req | Identifies the document kind. |
| `schema_version` | string `MAJOR.MINOR` | req | See the version rules. |
| `generated_at` | string | req | RFC 3339 UTC. The only field that may differ between two runs over unchanged inputs. |
| `projects` | array of Project | req | One per configured project, in config order. |
| `parse_report` | array of ReportEntry | req | `[]` when clean. |
| `forecast` | slot (#742) | opt | Reserved. |
| `actuals` | object\|null | opt | The actuals file this document read (see "Actuals" below). Added in 1.3 (#735). |

### Project — `projects[]`

| Path | Type | Req | Meaning |
|---|---|---|---|
| `projects[].project` | string | req | The `[project.<name>]` table name in `config.toml`. It may differ from the devdoc dir name. |
| `projects[].status` | `read` \| `no_wbs` \| `no_devdoc_dir` \| `unreadable` | req | See "Project status" below. |
| `projects[].status_reason` | string\|null | req | Null exactly when `read`; a non-empty reason otherwise. |
| `projects[].wbs_title` | string\|null | req | The parser's root title (`""` when none) when `read`, else null. |
| `projects[].nodes` | array of Node | req | Every node, leaf and parent, in source order. `[]` unless `read`. |
| `projects[].issues` | array of IssueEntry | req | One per distinct issue on this project's nodes. `[]` unless `read`. |
| `projects[].rollup` | Rollup\|null | req | Null unless `read`. |
| `projects[].lanes` | slot (#748) | opt | Reserved. |
| `projects[].forecast` | slot (#742) | opt | Reserved. |
| `projects[].actuals` | object\|null | opt | The project's overhead from the actuals file (see "Actuals" below). Added in 1.3 (#735). |

### Node — `projects[].nodes[]`

| Path | Type | Req | Meaning |
|---|---|---|---|
| `projects[].nodes[].id` | string | req | Opaque and unique within one document. It is deterministic over unchanged inputs but **not stable across edits to `WBS.md`**: join on `(project, issue)`, never on `id`. |
| `projects[].nodes[].parent` | string\|null | req | The parent's `id`; null at top level. |
| `projects[].nodes[].depth` | integer ≥ 1 | req | The parser's depth. |
| `projects[].nodes[].leaf` | boolean | req | The node has no children. |
| `projects[].nodes[].text` | string | req | The parser's text. |
| `projects[].nodes[].state` | `pending` `done` `skipped` `stuck` `in_progress` `blocked_external` `parked` | req | The parser's state. |
| `projects[].nodes[].glyph` | `" "` `x` `-` `!` `~` `?` `P` | req | The parser's glyph. Both enums mirror `STATE_GLYPHS` in `scripts/lib/wbs-parser.py` (a test holds them equal), and enums are closed, so a new parser state is a portfolio MAJOR bump. |
| `projects[].nodes[].source_line` | integer ≥ 1 | req | The node's line in `WBS.md`. |
| `projects[].nodes[].issue` | string\|null | req | `meta.issue` as written (`Issue-N`, `Issue-Fork-N`; no prefix stripped); null when absent. |
| `projects[].nodes[].meta` | object | req | The raw metadata, verbatim. |
| `projects[].nodes[].meta{}` | string\|array | — | Each metadata value. |
| `projects[].nodes[].meta{}[]` | string | — | Each entry of a list value. |
| `projects[].nodes[].meta_unknown_keys` | array | req | Metadata keys the parser did not know at generation time. |
| `projects[].nodes[].meta_unknown_keys[]` | string | — | One key. |
| `projects[].nodes[].est` | Est | req | The classified estimate (below). |
| `projects[].nodes[].satisfies` | array | req | `meta.satisfies` as a list: absent gives `[]`, a scalar gives one entry; entries as written. |
| `projects[].nodes[].satisfies[]` | string | — | One entry. |
| `projects[].nodes[].h` | integer\|null, 0..4 | req | `meta.h` when it is one digit 0–4 (quotes already stripped by the parser); null when absent or malformed. |
| `projects[].nodes[].depends_on` | array of Dep | req | `meta.depends_on`, one entry per id. |
| `projects[].nodes[].ready` | boolean\|null | req | True when the leaf is ready by the rule in [`commands/portfolio.md`](../commands/portfolio.md) ("Ready leaves"); false otherwise; null on a parent, and throughout a document whose readiness was not computed. |
| `projects[].nodes[].ready_via_parent_row` | boolean\|null | opt | On a leaf: true when at least one of its effective dependencies (its own plus every ancestor's) resolves to a row with children, false otherwise. Null on a parent and wherever `ready` is null. Such a row's state is hand-set today; once #788 lands, a `status_src: rollup` parent's state is derived, and this field's meaning does not change. Added in 1.1 (#727). |

### Models — `projects[].nodes[].models`

| Path | Type | Req | Meaning |
|---|---|---|---|
| `projects[].nodes[].models` | object | opt | On a leaf only: the leaf's planned model per class. Absent on a parent. Added in 1.2 (#890). |
| `projects[].nodes[].models.thinking` | ModelChoice\|null | req | The thinking-class choice; null when no leaf key and no `step_models` value applies, or the config value is not a model token. |
| `projects[].nodes[].models.thinking.value` | string | req | One `model_token_allowlist` token at generation time; `inherit` means the session model. |
| `projects[].nodes[].models.thinking.source` | `wbs` `project` | req | `wbs`: the leaf's own `thinking` key; `project`: the project's `step_models` table. |
| `projects[].nodes[].models.checking` | ModelChoice\|null | req | The checking-class choice, as `thinking`. |
| `projects[].nodes[].models.checking.value` | string | req | As `models.thinking.value`. |
| `projects[].nodes[].models.checking.source` | `wbs` `project` | req | As `models.thinking.source`, for the `checking` key. |

### Est — `projects[].nodes[].est`

Carried on every node. A parent's `est` is the operator's roll-up: it is
carried as written and never summed.

| Path | Type | Req | Meaning |
|---|---|---|---|
| `projects[].nodes[].est.raw` | string\|array\|null | req | Equals `meta.est`; null when absent. |
| `projects[].nodes[].est.raw[]` | string | — | One entry of a list value. |
| `projects[].nodes[].est.class` | `absent` `placeholder` `time` `non-time` `unparseable` | req | The #737 class. Only `time` counts as estimated; `pr` is `non-time`. |
| `projects[].nodes[].est.low_hours` | number\|null | req | `time` only: the low bound in hours. |
| `projects[].nodes[].est.high_hours` | number\|null | req | `time` only: the high bound; equal to the low bound for a single value. |
| `projects[].nodes[].est.quantity` | number\|null | req | `non-time` only: the number as written, e.g. `48`. |
| `projects[].nodes[].est.unit` | string\|null | req | `non-time` only: the unit as written, e.g. `pr`. |
| `projects[].nodes[].est.src` | `confirmed` \| `derived` \| null | req | Provenance of `est` alone (#754). Null means operator-owned: `est_src` absent **or any other value**. |

### Dep — `projects[].nodes[].depends_on[]`

| Path | Type | Req | Meaning |
|---|---|---|---|
| `projects[].nodes[].depends_on[]` | object | — | One dependency. |
| `projects[].nodes[].depends_on[].raw` | string | req | The entry as written. |
| `projects[].nodes[].depends_on[].scope` | `local` \| `foreign` | req | See "Dependency split" below. |
| `projects[].nodes[].depends_on[].project` | string | req | The named project; this project when local. |
| `projects[].nodes[].depends_on[].issue` | string | req | The issue id. |
| `projects[].nodes[].depends_on[].resolved` | boolean\|null | req | True when the entry resolves: a `local` entry to a node of this project whose `issue` equals the entry's `issue`; a `foreign` entry to such a node in the named project, which must be configured and read. A bare `Issue-N` resolves only locally. False otherwise: exactly the entries the parse report lists as `dep_unresolved`. Null only in a document whose readiness was not computed. |

### IssueEntry — `projects[].issues[]`

| Path | Type | Req | Meaning |
|---|---|---|---|
| `projects[].issues[].issue` | string | req | The issue id as written on its nodes. |
| `projects[].issues[].nodes` | array | req | Ids of every node carrying the issue, in order. Two or more means a duplicate within the project. |
| `projects[].issues[].nodes[]` | string | — | One node id. |
| `projects[].issues[].stuck` | Stuck\|null | req | Non-null when the issue dir has a `STUCK` file, or when the issue dir is present but cannot be read or verified (all-null fields; see `stuck_unreadable`). Null when the issue dir is not read (`issue_not_id`). |
| `projects[].issues[].checklist` | `absent` \| `open` \| `complete` | req | `absent`: no issue dir, no `checklist.md`, the issue dir is not read (`issue_not_id`), or `checklist.md` cannot be read (`checklist_unreadable`). `open`: a step is still to do. `complete`: every step is done or skipped. |
| `projects[].issues[].next_step` | string\|null | req | The name of the first step not `[x]`/`[-]` in the **active revision block** (the rule `next.sh` uses, `checklist_current_step` in `scripts/lib/checklist.sh`). Null unless `open`. |
| `projects[].issues[].next_step_number` | integer\|null | req | That step's number. Null unless `open`. |
| `projects[].issues[].parked` | boolean\|null | opt | True when the issue is a key of `[parked]` in devagent's state (`<devagent_home>/state/<project>.toml`) with a non-table value, whatever that value says: an operator park, a hold, a dependency wait or a displacement. devagent writes string values only; a sub-table (`[parked.Issue-2]`) is not read as a park. False when it is not, or when the project has no state file. Null when the state file could not be read, or the state directory cannot be searched (`state_unreadable`). Absent (before 1.4) reads as false. Added in 1.4 (#963). |
| `projects[].issues[].actuals` | object\|null | opt | The issue's actuals (see "Actuals" below). A slot reserved for #729, defined in 1.3 (#735). |
| `projects[].issues[].estimates` | slot (#736) | opt | Reserved: derived estimates. |

### Stuck — `projects[].issues[].stuck`

`step`, `reason` and `since` are copied **verbatim** from the `STUCK` file, and
each is null when its line is missing. The fourth, `kind` (1.4, #963), is
derived: the header's `Kind:` value by the rule `stuck_kind` uses, or `stuck`.
No format is promised for `since`. Since #909 every writer (`checklist-stuck.sh`,
`stuck.sh`, and `hold.sh` for a question, #962) emits `Created:` with
`date -Iseconds`, but a STUCK written before #909 keeps its writer's form and is
not rewritten: `stuck.sh` wrote a zoneless `%Y-%m-%d %H:%M`. Tightening the
promise for new files is a #725 follow-up. `Last good:` is not carried.

| Path | Type | Req | Meaning |
|---|---|---|---|
| `projects[].issues[].stuck.step` | string\|null | req | The `Step:` value. |
| `projects[].issues[].stuck.reason` | string\|null | req | The `Reason:` value. |
| `projects[].issues[].stuck.since` | string\|null | req | The `Created:` value. |
| `projects[].issues[].stuck.kind` | string\|null | opt | The `Kind:` value of the header (the lines before the first blank line or `## ` heading, one trailing CR stripped from each; a `Kind:` line must start at column 0; the first non-empty value, trimmed), or `stuck` when the header has none (every `STUCK` written before #962). Null when the `STUCK` file or the issue dir could not be read. A string, not an enum: `question` (a hold, #962), `stuck` and `watchdog` (#972) are in use, and a new kind needs no bump. Added in 1.4 (#963). |

### Rollup — `projects[].rollup`

The rollup counts **leaves only**; parents are never summed. Each leaf falls
into exactly one of three buckets: `estimated` (class `time`, `est.src` not
`derived`), `estimated_derived` (class `time`, `est.src` = `derived`) or
`unestimated` (every other class). The three buckets partition `leaves`.

| Path | Type | Req | Meaning |
|---|---|---|---|
| `projects[].rollup.by_state` | object | req | One Counts object per state; all seven keys are required. |
| `projects[].rollup.remaining` | object | req | Leaves whose state is not `done`/`skipped` (in-progress included). |
| `projects[].rollup.remaining.leaves` | integer | req | |
| `projects[].rollup.remaining.estimated` | integer | req | |
| `projects[].rollup.remaining.estimated_derived` | integer | req | |
| `projects[].rollup.remaining.unestimated` | integer | req | |
| `projects[].rollup.remaining.low_hours` | number | req | Sum of the `time` leaves' low bounds (derived included). |
| `projects[].rollup.remaining.high_hours` | number | req | Sum of their high bounds. |
| `projects[].rollup.remaining.non_time` | object | req | `non-time` totals per unit as written, e.g. `{"pr": 48}`. |
| `projects[].rollup.remaining.non_time{}` | number | — | One unit's total. |

Each `by_state` entry is a Counts object with four required integers:
`leaves`, `estimated`, `estimated_derived`, `unestimated`.

| State | Paths |
|---|---|
| pending | `projects[].rollup.by_state.pending`, `projects[].rollup.by_state.pending.leaves`, `projects[].rollup.by_state.pending.estimated`, `projects[].rollup.by_state.pending.estimated_derived`, `projects[].rollup.by_state.pending.unestimated` |
| done | `projects[].rollup.by_state.done`, `projects[].rollup.by_state.done.leaves`, `projects[].rollup.by_state.done.estimated`, `projects[].rollup.by_state.done.estimated_derived`, `projects[].rollup.by_state.done.unestimated` |
| skipped | `projects[].rollup.by_state.skipped`, `projects[].rollup.by_state.skipped.leaves`, `projects[].rollup.by_state.skipped.estimated`, `projects[].rollup.by_state.skipped.estimated_derived`, `projects[].rollup.by_state.skipped.unestimated` |
| stuck | `projects[].rollup.by_state.stuck`, `projects[].rollup.by_state.stuck.leaves`, `projects[].rollup.by_state.stuck.estimated`, `projects[].rollup.by_state.stuck.estimated_derived`, `projects[].rollup.by_state.stuck.unestimated` |
| in_progress | `projects[].rollup.by_state.in_progress`, `projects[].rollup.by_state.in_progress.leaves`, `projects[].rollup.by_state.in_progress.estimated`, `projects[].rollup.by_state.in_progress.estimated_derived`, `projects[].rollup.by_state.in_progress.unestimated` |
| blocked_external | `projects[].rollup.by_state.blocked_external`, `projects[].rollup.by_state.blocked_external.leaves`, `projects[].rollup.by_state.blocked_external.estimated`, `projects[].rollup.by_state.blocked_external.estimated_derived`, `projects[].rollup.by_state.blocked_external.unestimated` |
| parked | `projects[].rollup.by_state.parked`, `projects[].rollup.by_state.parked.leaves`, `projects[].rollup.by_state.parked.estimated`, `projects[].rollup.by_state.parked.estimated_derived`, `projects[].rollup.by_state.parked.unestimated` |

With the split carried per state and for `remaining`, a consumer can derive
both "pending" and "remaining" views without guessing.

### Actuals (#735)

Three optional fields carry `<devagent_home>/actuals.json`, the per-issue
actuals document `scripts/actuals.sh` builds (`commands/actuals.md`). The
producer computes no figure. It copies the file's objects unchanged, except its
`sources` rows, which it reduces (below); it copies neither the rows' `detail`
nor `inputs.archive`. Each of the three fields is null when the file is
missing, unreadable, not a usable actuals document, or more than 7 days older
than this document; an `actuals_unavailable` report entry per project then says
which, in its `cause` field from 1.6 (below). All three are absent when the
producer was not given the file (`portfolio.sh ready` builds without it). A slot
whose issue the file has no row for is null too.

The file has its own `actuals_version` (MAJOR.MINOR, under the version rules
above). This reader takes minors up to its own (`1.1`); a newer minor is an
unusable file, not one read with fields ignored. An `actuals_version` minor
ships with a portfolio schema minor.

**Why actuals are unavailable: `cause`** (1.6, #1271). From schema 1.6 each
`actuals_unavailable` entry carries `cause`, the field a consumer should read to
learn why. The producer sets it in the same branch that picks the message, so
the two never disagree. It is a string, not an enum: a later minor may add a
value, and a reader that meets a value it does not know treats the actuals as
unavailable for an unstated reason. Changing what an existing value means is a
major change. Below 1.6 no entry carries it.

<!-- editor: tests/test_portfolio.py::test_doc_lists_every_cause requires the
     rows between these markers to equal ACTUALS_CAUSES in scripts/lib/portfolio.py,
     in order. -->
<!-- actuals-causes:start -->
| Cause | Condition |
|---|---|
| `missing` | The file does not exist. |
| `unreadable` | The path is not a regular file (a directory, a FIFO, a dangling symlink), an OS error stops the read, or the bytes are not strict UTF-8 JSON: invalid UTF-8 or a BOM, a syntax error, a duplicate key, NaN or Infinity (or a number that overflows to it), or nesting too deep to parse. A torn or half-written file is `unreadable`, not `unusable`. |
| `unusable` | The file is strict JSON but not a usable actuals document (the first reason is in the message), including a newer `actuals_version` minor and a one-project document. |
| `stale` | The file was generated more than 7 days before this document. |
<!-- actuals-causes:end -->

From 1.6 the message names neither the actuals file's path nor the devagent
home, in its lead or its detail, and that does not change; below 1.6 it begins
with the file's absolute path. A detail may still quote the file's own content,
such as a repeated `unassigned` row's `cwd`. The rest of the message's wording
is not a contract and may change in any release.

**What the build read: `sources` and `hosts`** (1.7, #1272). From schema 1.7 a
top-level `actuals` object also carries `sources`, one row per distinct
(source, project, status) in the file, and `hosts`, the file's `inputs.hosts`.

<!-- editor: tests/test_portfolio.py::test_doc_lists_every_source_label requires
     the first column between these markers to name exactly the labels that
     scripts/lib/actuals.py and scripts/lib/milestones.py can write. -->
<!-- actuals-sources:start -->
| Source | `project` | What a row says |
|---|---|---|
| `archive` | null | `ok`: the transcript archive was read. `missing`: it was not. |
| `live` | null | `ok`: the building machine's live transcript dir was read. `missing`: it was not. |
| `transcript` | null | Only ever `missing`: at least one transcript file or archive host dir was skipped or cut short; any others were still read. It does not say how many. |
| `milestones` | set | `ok`: the project's milestones run completed. `missing`: it did not, and the project's `milestones` slots are null. |
| `tracker`, `fork tracker`, `mr`, `fork mr` | set | Only ever `missing`: the project's milestones run could not read that source. |
<!-- actuals-sources:end -->

How to read the rows:
- With an `ok` `milestones` row for a project, no `tracker`, `fork tracker`,
  `mr` or `fork mr` row means that the run reported no problem with that source.
  With a `missing` `milestones` row, the state of those four is not known.
- No row does not prove that a source was read. These leave no row: `fork
  tracker` and `fork mr` when the project has no fork tracker; `mr` when it has
  no origin tracker; `mr` or `fork mr` when no issue of its tracker was in
  scope; and `live` when the file was built with `actuals.sh --archive`.
- A project with no row at all had no milestones run in that build.
- The rows cannot tell an outage from a standing gap (a source that is not
  configured, say): the reason is in `detail`, which is not copied because it
  can hold paths and error text.
- `hosts` is copied unchanged (`actuals.sh` writes it sorted). `local` is the
  building machine's live dir, but an archive partition can have that name too.
  The building machine can also be listed under its own partition's name, when
  that partition holds transcripts that are no longer live, so the number of
  entries is not a number of machines.

Shared shapes, at each place they appear (`<P>` is the path of the holder):
- **Tokens** (`<P>.tokens`, object\|null): `main`, `subagents` and `total`
  (number ≥ 0, input-token equivalents weighted as cost-report weights them;
  `total` = `main` + `subagents`, the headline) and `raw`, one object per
  `message.model` sorted by model, with integer ≥ 0 counts `input`,
  `cache_read`, `cache_write_5m`, `cache_write_1h` and `output` (`(unknown)`
  when a call named no model). Null when no call was charged. An issue slot's
  Tokens may also carry `by_model` (1.5, #1281); overhead and unassigned
  Tokens do not.
- **Session** (`<P>.sessions[]`): `host` (the archive partition, `local` for a
  live dir), `cwd_slug` (the transcript dir name) and `session`, all strings.

**When: `spans`** (1.8, #1343, `actuals_version` 1.2). An issue slot's
`time.spans` has two lists of `{host, start, end}`, in UTC, both ends cut to
the whole second. Within one kind, one host's spans are in order and do not
overlap; neighbours can touch.
- `busy`: a session, main or subagent, was working on the issue, by the time
  rule. The spans' lengths sum to `agent_wall_s`, within a second per span,
  when all the issue's sessions ran on one host.
- `waiting`: a main session had ended its turn, asked a question or shown a
  permission prompt, and the operator had not yet replied. It ends at the
  operator's next input. Nights count. **A wait shorter than three minutes is
  left out** (`time_rule.waiting_min_s` in `actuals.json`, not copied here).
  A wait ending in a permission answer includes the tool's own run. A
  question can be open while another call runs, so the two kinds can overlap.
- No wait is recorded for a turn that nobody answered later in the same
  transcript, for a message typed after an interrupt or an API error, for a
  denied tool prompt (its gap counts as busy), or for a gap that ends in an
  automated message. So a missing wait does not prove that none happened.
- A wait belongs to the issue in force when it starts, and can run past the
  issue's finish: a reader that wants only the time before it cuts it there.
- `host` is the archive partition. A live transcript's span carries the
  building machine's own archive name, never the placeholder `local` that
  `sessions[].host` and `actuals.hosts` use, so a span's host may be missing
  from `actuals.hosts`.

Since schema 1.5 (#1281, `actuals_version` 1.1) an issue slot may carry
`time.kinds` and `tokens.by_model` (rows below; absent, even in a 1.5
document, when copied from an older actuals file). The `kinds`
`devagent`/`other` split is version-dependent (`devagent` is matched against
the running plugin's `scripts/` tree, so a rebuild over old transcripts after
a script is renamed or removed moves its waits to `other`).

| Path | Type | Req | Meaning |
|---|---|---|---|
| `projects[].issues[].actuals.milestones` | array\|null | req | Dated events in the milestones report's order. Null when that project's milestones run failed outright: not the same as `[]`, no events. A run that completed with one of its own sources missing (a tracker outage) still gives an array of the events it read; from 1.7 the top-level `actuals.sources` has a `missing` row for that source and project. |
| `projects[].issues[].actuals.milestones[]` | object | — | One event. |
| `projects[].issues[].actuals.milestones[].at` | string | req | The event time as its source wrote it. |
| `projects[].issues[].actuals.milestones[].event` | string | req | The milestones vocabulary (`opened`, `step_done`, `mr_merged`, ...). A plain string: the vocabulary can grow. |
| `projects[].issues[].actuals.milestones[].source` | string | req | Where it was read, as milestones.sh reports it: the issue's tracker URL, the MR's URL (its ref when the backend gives none), or the checklist line as `<issue-dir>/checklist.md:<line>`. |
| `projects[].issues[].actuals.milestones[].step` | string | opt | Added in 1.8 (#1343): the checklist step the event is about, a name from the checklist's own step rows. On `step_done` and `step_note` rows. Absent on others, and in a slot copied from an actuals file below `actuals_version` 1.2. |
| `projects[].issues[].actuals.milestones[].revision` | integer ≥ 0 | opt | Added in 1.8 (#1343): the checklist revision. On every row read from a checklist; absent as `step` is. |
| `projects[].issues[].actuals.sessions` | array | req | The sessions the figures came from; `[]` when none. |
| `projects[].issues[].actuals.time` | object\|null | req | Seconds under `actuals.json`'s `time_rule` (read it there; the portfolio does not copy it): `agent_busy_s`, `agent_wall_s` (the headline), `operator_s` (numbers ≥ 0), and the integer counts `operator_events`, `returns_after_absence`, `fallback_events`. Null when the issue has no transcript calls. |
| `projects[].issues[].actuals.time.kinds` | object | opt | Added in 1.5 (#1281): busy seconds per kind of `cost-report --time` (#1167), one key per kind cost-report defines (`model`, `tests`, `ci`, `devagent`, `git`, `agents`, `other`), each present and 0 when none. The set is open: a reader ignores a kind name it does not know. Absent in a slot copied from an actuals file below `actuals_version` 1.1: not measured, never 0. |
| `projects[].issues[].actuals.time.kinds{}` | object | — | One kind: its busy seconds in the main session and in subagents, values unchanged from cost-report's `busy_by_kind_s`. |
| `projects[].issues[].actuals.time.kinds{}.main` | number ≥ 0 | req | Seconds in the main session. |
| `projects[].issues[].actuals.time.kinds{}.subagents` | number ≥ 0 | req | Seconds in subagents. |
| `projects[].issues[].actuals.time.spans` | object | opt | Added in 1.8 (#1343): when the issue was worked on and when it waited for the operator ("When: `spans`" above). Absent when nothing was timed, or in a slot copied from an actuals file below `actuals_version` 1.2: not measured, never zero. |
| `projects[].issues[].actuals.time.spans.busy` | array | req | When a session, main or subagent, was busy on the issue. `[]` when only waits were timed. |
| `projects[].issues[].actuals.time.spans.busy[]` | object | — | One span. |
| `projects[].issues[].actuals.time.spans.busy[].host` | string | req | The machine, as for every span (see above). |
| `projects[].issues[].actuals.time.spans.busy[].start` | string | req | `YYYY-MM-DDTHH:MM:SSZ`, cut to the second. |
| `projects[].issues[].actuals.time.spans.busy[].end` | string | req | Likewise; it can equal `start` for a span under a second. |
| `projects[].issues[].actuals.time.spans.waiting` | array | req | When a main session waited for the operator. `[]` when there was no wait of three minutes or more. |
| `projects[].issues[].actuals.time.spans.waiting[]` | object | — | One span. |
| `projects[].issues[].actuals.time.spans.waiting[].host` | string | req | The machine, as for every span (see above). |
| `projects[].issues[].actuals.time.spans.waiting[].start` | string | req | `YYYY-MM-DDTHH:MM:SSZ`, cut to the second. |
| `projects[].issues[].actuals.time.spans.waiting[].end` | string | req | Likewise; it can equal `start` for a span under a second. |
| `projects[].issues[].actuals.tokens` | Tokens | req | The issue's token cost; an issue slot's Tokens may also carry `by_model`. |
| `projects[].issues[].actuals.tokens.by_model` | object | opt | Added in 1.5 (#1281), issue slots only: each `raw` row's model to that row's weighted total (cost-report's weights, the same for every model: a share of weighted tokens, not of cost). Sums to `total` to rounding. Absent in a slot copied from an actuals file below `actuals_version` 1.1: not measured, never 0. |
| `projects[].issues[].actuals.tokens.by_model{}` | number ≥ 0 | — | One model's weighted tokens, rounded to 2 decimals. |
| `projects[].actuals.overhead` | object\|null | req | Calls with no issue that the cost report placed on this project; null when none. |
| `projects[].actuals.overhead.rules` | object | req | Calls placed per rule: `projects[].actuals.overhead.rules.hint` (a session hint naming the project) and `projects[].actuals.overhead.rules.cwd` (the call's working directory under one of its dirs), integers ≥ 0. |
| `projects[].actuals.overhead.sessions` | array | req | Sessions. |
| `projects[].actuals.overhead.tokens` | Tokens | req | The overhead's token cost. |
| `actuals.actuals_version` | string | req | The file's version. |
| `actuals.generated_at` | string | req | When the file was built, `YYYY-MM-DDTHH:MM:SSZ`. |
| `actuals.unassigned` | array | req | Overhead no project claims, one row per working directory. |
| `actuals.unassigned[]` | object | — | One row. |
| `actuals.unassigned[].cwd` | string | req | The normalised working directory; `(no cwd)` when none was recorded. |
| `actuals.unassigned[].sessions` | array | req | Sessions. |
| `actuals.unassigned[].tokens` | Tokens | req | The row's token cost. |
| `actuals.sources` | array | opt | Added in 1.7 (#1272); written whenever `actuals` is an object, from 1.7. What the actuals build consulted: the file's `sources` rows reduced to their distinct (source, project, status), without `detail`, sorted by source, then project (null first), then status. A row naming a project not in `projects[]` is dropped; a row with a null project is always kept. `[]` when no row is left. |
| `actuals.sources[]` | object | — | One distinct row. |
| `actuals.sources[].source` | string | req | The source's label. An open string: a later build may add one, so ignore a label you do not know. |
| `actuals.sources[].project` | string\|null | req | The project the row is about; null when it is about the whole build. |
| `actuals.sources[].status` | string | req | `ok` or `missing`; closed (a third value is a major change). `ok`: the source was read. `missing`: it was not, or for `transcript` not fully. |
| `actuals.hosts` | array | opt | Added in 1.7 (#1272); written whenever `actuals` is an object, from 1.7. The file's `inputs.hosts`: each host of which at least one transcript dir was opened, whether or not a transcript in it could be read. |
| `actuals.hosts[]` | string | — | One host name: an archive partition, or `local` for the building machine's live dir. |

| Shape | Paths |
|---|---|
| issue time | `projects[].issues[].actuals.time.agent_busy_s`, `projects[].issues[].actuals.time.agent_wall_s`, `projects[].issues[].actuals.time.operator_s`, `projects[].issues[].actuals.time.operator_events`, `projects[].issues[].actuals.time.returns_after_absence`, `projects[].issues[].actuals.time.fallback_events` |
| issue sessions | `projects[].issues[].actuals.sessions[]`, `projects[].issues[].actuals.sessions[].host`, `projects[].issues[].actuals.sessions[].cwd_slug`, `projects[].issues[].actuals.sessions[].session` |
| issue tokens | `projects[].issues[].actuals.tokens.main`, `projects[].issues[].actuals.tokens.subagents`, `projects[].issues[].actuals.tokens.total`, `projects[].issues[].actuals.tokens.raw`, `projects[].issues[].actuals.tokens.raw[]`, `projects[].issues[].actuals.tokens.raw[].model`, `projects[].issues[].actuals.tokens.raw[].input`, `projects[].issues[].actuals.tokens.raw[].cache_read`, `projects[].issues[].actuals.tokens.raw[].cache_write_5m`, `projects[].issues[].actuals.tokens.raw[].cache_write_1h`, `projects[].issues[].actuals.tokens.raw[].output` |
| overhead sessions | `projects[].actuals.overhead.sessions[]`, `projects[].actuals.overhead.sessions[].host`, `projects[].actuals.overhead.sessions[].cwd_slug`, `projects[].actuals.overhead.sessions[].session` |
| overhead tokens | `projects[].actuals.overhead.tokens.main`, `projects[].actuals.overhead.tokens.subagents`, `projects[].actuals.overhead.tokens.total`, `projects[].actuals.overhead.tokens.raw`, `projects[].actuals.overhead.tokens.raw[]`, `projects[].actuals.overhead.tokens.raw[].model`, `projects[].actuals.overhead.tokens.raw[].input`, `projects[].actuals.overhead.tokens.raw[].cache_read`, `projects[].actuals.overhead.tokens.raw[].cache_write_5m`, `projects[].actuals.overhead.tokens.raw[].cache_write_1h`, `projects[].actuals.overhead.tokens.raw[].output` |
| unassigned sessions | `actuals.unassigned[].sessions[]`, `actuals.unassigned[].sessions[].host`, `actuals.unassigned[].sessions[].cwd_slug`, `actuals.unassigned[].sessions[].session` |
| unassigned tokens | `actuals.unassigned[].tokens.main`, `actuals.unassigned[].tokens.subagents`, `actuals.unassigned[].tokens.total`, `actuals.unassigned[].tokens.raw`, `actuals.unassigned[].tokens.raw[]`, `actuals.unassigned[].tokens.raw[].model`, `actuals.unassigned[].tokens.raw[].input`, `actuals.unassigned[].tokens.raw[].cache_read`, `actuals.unassigned[].tokens.raw[].cache_write_5m`, `actuals.unassigned[].tokens.raw[].cache_write_1h`, `actuals.unassigned[].tokens.raw[].output` |

A filled `projects[].issues[].actuals`, then its empty form: an issue whose
milestones source was missing and that no transcript call was charged to.

<!-- editor: tests/test_portfolio_schema.py::test_doc_actuals_example_validates
     runs each json block between these markers through check_at. -->
<!-- actuals-example:start -->
```json
{
  "milestones": [
    {"at": "2026-11-01T14:02:11Z", "event": "opened", "source": "https://github.com/acme/alpha/issues/4"},
    {"at": "2026-11-02 09:15", "event": "step_done", "source": "Issue-4/checklist.md:31", "step": "draft", "revision": 1},
    {"at": "2026-11-03T18:40:00Z", "event": "mr_merged", "source": "https://github.com/acme/alpha/pull/9"}
  ],
  "sessions": [
    {"cwd_slug": "-work-alpha", "host": "h1", "session": "0b7c2f1e-5d1a-4c55-9a43-3f1d2e8b9c10"}
  ],
  "time": {
    "agent_busy_s": 5400.0, "agent_wall_s": 4980.5, "fallback_events": 0,
    "operator_events": 12, "operator_s": 610.0, "returns_after_absence": 2,
    "kinds": {
      "agents": {"main": 0.0, "subagents": 0.0}, "ci": {"main": 0.0, "subagents": 0.0},
      "devagent": {"main": 300.0, "subagents": 0.0}, "git": {"main": 100.0, "subagents": 0.0},
      "model": {"main": 3000.0, "subagents": 900.0}, "other": {"main": 500.0, "subagents": 0.0},
      "tests": {"main": 600.0, "subagents": 0.0}
    },
    "spans": {
      "busy": [
        {"host": "h1", "start": "2026-11-02T08:01:20Z", "end": "2026-11-02T09:15:42Z"},
        {"host": "h1", "start": "2026-11-02T09:31:05Z", "end": "2026-11-02T09:39:43Z"}
      ],
      "waiting": [{"host": "h1", "start": "2026-11-02T09:15:42Z", "end": "2026-11-02T09:31:05Z"}]
    }
  },
  "tokens": {
    "main": 1700000.0, "subagents": 329120.0, "total": 2029120.0,
    "raw": [
      {"cache_read": 15800000, "cache_write_1h": 120000, "cache_write_5m": 0,
       "input": 3120, "model": "claude-opus-5-5", "output": 41200}
    ],
    "by_model": {"claude-opus-5-5": 2029120.0}
  }
}
```

```json
{"milestones": null, "sessions": [], "time": null, "tokens": null}
```
<!-- actuals-example:end -->

Its `raw` weighs back to `total`: 3120 + 0.1 × 15800000 + 2 × 120000 + 5 × 41200 = 2029120.

### ReportEntry — `parse_report[]`

| Path | Type | Req | Meaning |
|---|---|---|---|
| `parse_report[]` | object | — | One problem met while reading the inputs. |
| `parse_report[].project` | string | req | The project it concerns. |
| `parse_report[].source_line` | integer\|null, ≥ 1 | req | The `WBS.md` line; null when not tied to a line. |
| `parse_report[].kind` | string | req | An **open vocabulary** defined by #726. Readers accept unknown kinds. |
| `parse_report[].message` | string | req | Human-readable text. |
| `parse_report[].cause` | string | opt | Added in 1.6 (#1271). Set on `actuals_unavailable` entries only and absent (never null) on every other kind: why the actuals are unavailable. The values in use are `missing`, `unreadable`, `unusable` and `stale` ("Actuals" above). A string, not an enum. |

## Semantics

**Project status.** `no_devdoc_dir`: the project has no devdoc dir configured,
or the dir is absent or not a directory. `no_wbs`: the dir exists but has no
`WBS.md` file. `unreadable`: the devdoc dir exists but could not be read, or
`WBS.md` is present but is not a readable regular file, or it failed to parse. `read`: parsed. `status_reason` is null exactly when `read`
and non-empty otherwise.

**Duplicates.** An issue that appears on two nodes of one project has one
IssueEntry whose `nodes` lists both ids. Two projects naming the same issue id
each have their own IssueEntry: the join key is `(project, issue)`.

**Issue-less leaves.** A leaf with no `issue` is an ordinary node. It is counted
in the rollup, has no IssueEntry, and carries its own `est.src` on the node.

**Dependency split** (#887's grammar). An entry is foreign or own-prefixed
exactly when it holds one `:` and both halves fullmatch the parser's
`ID_TOKEN_RE`. Then `project` is the left half and `issue` the right; `scope` is
`foreign` unless the left half is this project (`alpha:Issue-9` in `alpha` is
`local`). Every other entry is `local`, with `project` = this project and
`issue` = `raw`. So `":Issue-1"`, `"a:b:c"` and `Issue-Fork-134` are local raw
ids. A malformed prefixed entry is a local id that resolves to nothing.

**`meta_unknown_keys` in the example** is illustrative of the parser at the
time of writing (`est_src`, `satisfies` and `h` were not yet known keys). It is
not a key list, and readers must not treat it as one.

**`parse_report` in the example** is illustrative too: it is `[]`, but the
producer would report n5's `h` (`h_malformed`) and n6's `est`
(`est_unparseable`). The example is not wrong; do not "fix" it to match.

**Estimate classes.** The WBS key contract owns range syntax and unit
factors (spec §13.1, `classify_estimate`, #737); the schema carries the result
and converts nothing. `low_hours` and `high_hours` are agent hours. A range
such as `2-4d` is `time`, with `high_hours` its high bound.

**Models** (#890). On each leaf, `models.thinking` and `models.checking` are
the leaf's own key when it is one `model_token_allowlist` token (`source:
wbs`); else the project's `step_models` class key, then `default` (`source:
project`; an empty value is unset); else null. A malformed leaf key counts as
absent and falls through to the project; a project value that is not a token
gives null, with no fall-through to `default`. Each bad value is a `bad_model`
report entry. `inherit` means the session model, not a choice. Parents carry
no `models`. The field shows the plan, not the run: no issue body, marker or
dispatch is read.

### Who writes each field

| Field or member | Writer |
|---|---|
| Every field, at generation time | #726 (the producer) |
| `est.class`, `est.low_hours`, `est.high_hours`, `est.quantity`, `est.unit` | #726, through the WBS key contract's `classify_estimate` (`scripts/lib/wbs-parser.py`, #737; units, factors and range syntax in spec §13.1); a range gives a low and a high bound |
| `est.src` (`confirmed`, `derived`, null) | #726, from `meta.est_src` (#754). A value other than `confirmed`/`derived` reads as null; #726 also reports it in `parse_report` under a kind it names. |
| `satisfies`, `h` | #726, from the known keys #888 adds |
| `models` | #890, from the leaf's `thinking`/`checking` keys, else the project's `step_models` class then `default`, read by `portfolio.sh` through `config_get_project_field` |
| `depends_on[].scope`, `.project`, `.issue` | #726, by the split rule above (#887) |
| `ready`, `ready_via_parent_row`, `depends_on[].resolved` | #727, by the readiness rule in `commands/portfolio.md` |
| `stuck` | #726, from the issue dir's `STUCK` file; `stuck.kind` #963, by `stuck_kind`'s header rule |
| `parked` | #963, from the `[parked]` keys of `<devagent_home>/state/<project>.toml`, read by `portfolio.sh` with `_toml.py list-keys`' rules (batched in one `list-keys-many` since #1046; never written) |
| `checklist`, `next_step`, `next_step_number` | #726, from the issue dir's `checklist.md` |
| `parse_report[].kind` | #726 (open vocabulary) |
| `parse_report[].cause` | #1271, from the `read_actuals` branch that picks the `actuals_unavailable` message |
| `projects[].issues[].actuals`, `projects[].actuals`, top-level `actuals` | #735, copied from `<devagent_home>/actuals.json` (`scripts/actuals.sh`) |
| `lanes`, `forecast`, `estimates` slots | #748, #742, #736 — null until each defines its slot |

## The checker

    usage: portfolio-check.py <document.json>

It reads the file as strict JSON: UTF-8 with no BOM, no `NaN`/`Infinity`
(nor a number such as `1e400` that overflows to it), no duplicate keys, and no
nesting deeper than the interpreter's stack. Then it runs the version preflight (object, `schema` id,
`schema_version` form, major) and validates the structure. Errors go to stderr,
one per line, prefixed `portfolio-check: `. stdout stays silent.

<!-- editor: test_doc_states_usage_and_exit_codes requires the usage line above
     to equal USAGE in portfolio-check.py, and one table row per exit code. -->

| Exit | Meaning |
|---|---|
| `0` | Valid. At a newer minor, also prints "document is schema X, newer than this reader's Y; fields this reader does not know are ignored". |
| `1` | Invalid: not a JSON object, not a portfolio document, a malformed `schema_version`, or structural errors. |
| `2` | Could not run: a usage error, an unreadable file, input that is not strict JSON, or a schema load error. |
| `3` | Unsupported major version. The message names both versions: `unsupported portfolio schema_version "2.0": this reader supports major 1 (schema 1.8)`. |

Structural errors name a JSONPath-like location, such as
`$.projects[0].nodes[2].est.class: 'quantity' is not one of ...`,
`$.projects[0]: missing required field status`,
`$.projects[0].nodes[1].h: 5 is outside 0..4`, or
`$.projects[0].x: unknown field`.

The checker uses only the Python standard library (3.10+; the tests prove it
with an import walk and a `python -I -S` run), so no dependency manifest exists.

### What this checker does not decide (owned by #726)

Exit `0` means **structurally well-formed**, nothing more. Cross-field
consistency belongs to the producer, whose own correctness check cannot rest on
this exit code: `invariant_violations` in `scripts/lib/portfolio.py` checks the
rules below (I1–I19), and the producer writes a document only when both pass.
The checker does not verify that:

- node ids are unique, nodes ascend by `source_line`, and `parent` names an
  earlier, shallower node of the same project;
- `leaf` matches the parent links, and `ready` is null on parents;
- `issue`, `est.raw`, `est.src`, `satisfies`, `h` and `depends_on[].raw` agree
  with `meta`;
- an estimate's class agrees with its hour, quantity and unit fields;
- `issues` holds exactly one entry per distinct node issue, listing exactly its nodes;
- `meta_unknown_keys` is a duplicate-free subset of the `meta` keys;
- project names are unique, and each status agrees with `nodes`, `issues`,
  `rollup`, `wbs_title` and `status_reason`;
- `rollup` equals a recomputation from the nodes;
- `checklist` is `open` exactly when the next-step fields are set;
- a report entry names a project in the document;
- `ready`, `ready_via_parent_row` and `depends_on[].resolved` are either all
  null or all equal to a recomputation by the readiness rule (I16). `ready` is
  recomputed only in a document at the producer's own minor (version rule 7,
  #963); at another minor it is taken as written;
- `models` sits on leaves only (on every leaf from minor 2) and agrees with
  the leaf's `thinking`/`checking` keys (I17). The project rung is not
  re-derivable from the document, since `step_models` is not in it;
- from minor 6, an `actuals_unavailable` report entry carries `cause` and no
  other kind does (I18, #1271); a document below minor 6 is not checked for it;
- from minor 7, a non-null top-level `actuals` carries `sources` and `hosts`,
  and every non-null `sources[].project` names a project in the document (I19,
  #1272); a document below minor 7 is not checked for it.

### Report kinds (#726, #727)

The producer's `parse_report[].kind` vocabulary, in report order. Entries are
ordered by project (config order), then `source_line` (null first), then this
table's order, then message. The vocabulary stays open: readers accept kinds
they do not know. A project's status is not repeated in the report.

<!-- editor: tests/test_portfolio.py::test_doc_lists_every_kind requires the
     rows between these markers to equal KINDS in scripts/lib/portfolio.py,
     in order. -->
<!-- report-kinds:start -->
| Kind | `source_line` | When |
|---|---|---|
| `leaf_no_issue` | node | A leaf has no `issue:` key, or it is `""`. A non-string `issue` gives only `issue_malformed`. |
| `issue_not_id` | node | `issue` is a string that is not an issue id (`ID_TOKEN_RE`), ends in `.`, or matches an issue dir in the devdoc's listing only case-insensitively; its issue dir is not read. |
| `dep_unresolved` | node | One per `depends_on` entry that names no issue: none in this project, a project that is not configured, a project whose WBS was not read, or no such issue in the named project. |
| `dep_skipped` | node | One per `depends_on` entry that resolves to a skipped row; leaves that depend on it are not ready. |
| `dep_cycle` | node | One per dependency cycle (effective dependencies, ancestors' included), at its first member; the message names every member; its leaves are not ready. |
| `parent_done_leaf_pending` | node | A node marked done with pending leaves under it; those leaves can still be ready. |
| `duplicate_issue` | node | Each later node carrying an issue already seen in the project; the message names the first line. |
| `est_unparseable` | node | The estimate class is `unparseable`. |
| `tok_unparseable` | node | The `tok` value's class is `unparseable`. |
| `est_src_invalid` | node | `est_src` is present but not `confirmed` or `derived` (`est.src` reads as null). |
| `h_malformed` | node | `h` is present but not one digit 0–4 (`h` reads as null). |
| `bad_model` | node or null | A model value that is not one `model_token_allowlist` token (#890). At a leaf's line: its `thinking` or `checking` key, once per class (the key counts as absent and the project rung applies); a parent's key is not reported. With a null line: a project `step_models` value a class resolves to, once per (project, class); that class is null, with no fall-through to `default`, and a bad `default` no class reaches is not reported. |
| `issue_malformed` | node | `issue` is present but not a string (the node carries no issue). |
| `unknown_meta_key` | node | One per `meta_unknown_keys` key that the producer does not consume (`est_src`, `satisfies`, `h`, `thinking` and `checking` are consumed). |
| `meta_unreadable` | node | A metadata block the parser could not read as written: a key with no `:`, an empty key, an unmatched `[`, an unterminated quote, a key holding `,`, a value holding `: ` (a missing comma), a value holding a known key followed by `:` with no space (`est:1w`, a missing comma), a `{` that never closes, or a `{...}` block that is not at the end of the line or holds a brace. |
| `meta_duplicate_key` | node | A metadata key that appears twice; the last value is kept. |
| `near_miss_line` | line | A line outside a fence shaped like a node (a list marker, then `[`) that is not one. An inline link bullet (`- [text](url)`) is not reported; a bracket holding nothing or one checkbox glyph before `(` still is. |
| `parser_warning` | line or null | A warning the parser printed on stderr, at the line it names. |
| `directive_warning` | line | A malformed `wbs-exclude` or `wbs-scope` directive line. |
| `checklist_unreadable` | null | An issue dir or its `checklist.md` cannot be read, `checklist.md` is not a regular file (a FIFO, a directory, a dangling symlink; it is never opened), it holds a step number beyond the interpreter's integer-string limit, it has no step rows in its active revision block, or the issue dir is present but its spelling cannot be verified because the devdoc listing failed (`checklist` reads `absent`). |
| `stuck_unreadable` | null | An issue dir or its `STUCK` cannot be read, `STUCK` is not a regular file (a FIFO, a directory, a dangling symlink; it is never opened), or the issue dir is present but its spelling cannot be verified because the devdoc listing failed (`stuck` has all-null fields). |
| `actuals_unavailable` | null | One per project when `<devagent_home>/actuals.json` (#735) does not exist, cannot be read, is not a usable actuals document (the first reason), or was generated more than 7 days before the document; every `actuals` slot, project field and the top-level `actuals` are then null. From 1.6 it carries `cause`, which says which ("Actuals"), and its message names neither the actuals file's path nor the devagent home; read `cause`, not the message, whose wording is not a contract. |
| `state_unreadable` | null | One per project whose devagent state file exists but cannot be loaded or whose `[parked]` is not a table (`_toml.py list-keys` exit 2 or 3); its issues carry `parked: null` and its leaves with an issue are not ready. The message does not name the state path. |
<!-- report-kinds:end -->

## Deferred

- **Token estimates.** The key is `tok` (#737); `classify_estimate("tok", …)`
  classifies the value a node's `meta` carries, and the producer reports an
  unparseable one as `tok_unparseable`. Leaves now carry the `tok_src`
  provenance key (#754; read by `wbs-parser.py`'s `estimate_provenance`, and
  shown as written in `meta`); the typed field arrives in a later minor bump
  (owner #941).
