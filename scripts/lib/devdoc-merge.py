#!/usr/bin/env python3
"""devdoc-merge.py — merge devDoc files by entry, three-way (#1365).

Cleanup's devDoc sync (scripts/lib/devdoc-repo.sh, #1148) refuses any merge
that conflicts. For the files whose conflicts are nearly always edits that do
not disagree (WBS.md, WBS-ownership.jsonl and the pothole registers), this
module merges them by entry against the merge base, under fixed rules, or
refuses with one line naming the file, the entry and the key. It reads blob
files and writes merged files; it never runs git.

CLI:
    python3 -I -X utf8 devdoc-merge.py <manifest> <theirs-name> <cite-re>
    python3 -I -X utf8 devdoc-merge.py --same <list>

The manifest is LF text, one TAB-separated line per path:

    <kind> TAB <repo path> TAB <base> TAB <ours> TAB <theirs> TAB <out>

`<kind>` is one of KINDS. A side that is absent at its commit is `-`. Every
blob and `<out>` path is RELATIVE to the manifest's own directory (resolved
against `dirname(manifest)`), so no MSYS or Windows path is ever read from
file contents; an absolute path is a usage error. Lines run in KINDS order,
then manifest order within a kind. A `wbs-context` line is read, not written:
its `<out>` holds the merged WBS.md of that directory (taken from git's own
merge), for an ownership merge whose WBS.md is not itself in the manifest.
`<theirs-name>` names the other side in refusals (`origin/main`). `<cite-re>`
is potholes.sh's POTHOLES_CITE_TAIL_RE, passed through so the citation grammar
is spelled once (Issue-585).

Exit codes:
    0  every <out> was written
    1  a refusal: nothing was written, and stdout is exactly one line,
       `<repo path>: <detail>`
    2  usage, or any internal error (a merged text that
       would not re-parse to the computed rows included), on stderr. The CLI
       catches every exception, so exit 1 is always a well-formed refusal.

I/O is bytes decoded as UTF-8; nothing is written in text mode. A line ends
at \\r\\n, \\n or \\r only (_split_lines); any other character stays in its line.

--same (#1365 review): for a path git merged cleanly, whether git's own merged
text stands. <list> is LF text, one TAB-separated line per path, its files
relative to the list's directory as the manifest's are:

    <kind> TAB <repo path> TAB <git's merged blob> TAB <the entry merge's out>

stdout is the repo path of every line whose git blob stands (same_text), one per
line; exit 0, or 2 on any error. git's text stands unless it is defective: read
by this module's own readers it holds an issue on two rows, or other rows,
values or parents (other entries, for an ownership file or a register) than the
entry merge computed. Order is not compared, so a clean merge that kept both
sides' moves is kept.

WBS rows (Task 1 of #1365). Rows are read with wbs-parser.py's own parse_text
(loaded with importlib from this directory, as wbs-estimate.py does; there is
no second parser here). An entry is `("issue", id)` for a row with `issue:`,
else `("row", parent key, text, n)`, n counting same-text issue-less siblings
under that parent from 1. One issue on two rows on any side refuses. Each
row's values merge three-way in groups (GROUPS, then every other meta key on
its own): a value only one side changed is taken; both changed differently
follows the group's rule (_RULES) or refuses. On a row both sides added (absent
from the base) a group only one side holds is taken from that side, and so is
a field only one side holds in a group whose other fields are equal; any
other group both sides hold with different values follows the rule or
refuses. A merged row comes from the side whose line already holds the merged
values, verbatim; else from the body side's line, re-rendered as a one-line
document by wbs-parser.py's render_document (U2). Every output line
takes the sides' dominant line ending; sides that disagree refuse. The merged
text must add no parser warning neither side had (new_warnings).

WBS structure (Task 2). Each row carries its trailer (the non-node lines after
its line) and its end (the blank lines that close its subtree, Doc). Lines a base
row's trailer lost on both sides to rows each side added after it are written
once, after the last of those rows (_share_trailers); changed on either side,
or on more than one added row of one side, they refuse. The
preamble (the lines before the first row), each trailer and each end merge as
whole values, three-way; changed on both sides, they refuse. The parent merges
three-way; changed on both sides it refuses, except that a real title picked
over a placeholder brings its side's parent (the row stays under its epic). A
row deleted on one side and unchanged on the other is dropped; deleted against
changed refuses, and so does a dropped row with a merged row under it. Each
parent's children are ordered by weave(): one side's moves are kept, and both
sides' when they moved different rows. A row whose line would sit at
another depth than its body side gives it refuses. The merged text is
re-parsed and must hold exactly the computed rows (_post_check), else exit 2.
An absent side is an empty document (CLI only: the sync leaves a path absent
on either side to git); a path absent on both sides is a usage error (git's
result stands, so it is never in the manifest).

Ownership records (Task 3). WBS-ownership.jsonl is read with wbs-estimate.py's
own reader (_parse) and written with its Record.text() (sorted, LF, the
header), both loaded with importlib, never copied; a side that reader refuses
refuses the merge. An entry is (identity, key), identities as wbs-estimate.py's
leaf_identity and index_leaves give them. A change on one side is taken; two
different changes take the side that matches the merged WBS.md row, else
refuse. No output entry may stop matching its row (unless it did not match on
every side it came from); an entry whose row is gone is kept (Issue-754). The
merged WBS.md comes from the directory's wbs line, or its wbs-context line
(`-`: absent in the merged tree, which refuses).

Pothole registers (Task 4). A side is its preamble (the lines before the first
`## `) and its sections, keyed by heading: each a heading, lead lines, `- `
entries and tail lines; a non-entry line between entries, a heading twice, or
one entry line twice in a section refuses. The preamble, leads and tails merge
as whole values (one side's change taken; both changed differently refuses
naming the section); sections are ordered by weave(). An entry is its line; a
base entry missing on one side is the one new line there in its section whose
citation tokens (cite_re, case-insensitive) are a superset of its own (U4),
else deleted; zero, two or a shared candidate refuse. A change on one side is
taken; deleted against changed refuses; changed on both sides merges word by
word against the base (difflib, autojunk off), citation union written last.
"""

from __future__ import annotations

import contextlib
import difflib
import functools
import importlib.util
import io
import os
import re
import sys
from collections import Counter
from pathlib import Path


def _load(name: str, filename: str):
    path = Path(__file__).resolve().parent / filename
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


wbs_parser = _load("_devdoc_merge_wbs_parser", "wbs-parser.py")

KINDS = ("wbs", "wbs-context", "ownership", "potholes")
ABSENT = "-"
USAGE = "usage: devdoc-merge.py <manifest> <theirs-name> <cite-re> | --same <list>"


class Refusal(Exception):
    """A merge no rule covers: the CLI prints `<repo path>: <detail>`, exit 1."""

    def __init__(self, detail: str):
        super().__init__(detail)
        self.detail = detail


class UsageError(Exception):
    """A bad command line or manifest: exit 2."""


# ---------------------------------------------------------------- WBS reading

class Row:
    """One node line of a WBS.md side."""

    __slots__ = ("key", "glyph", "text", "meta", "parent", "depth", "index",
                 "body", "trailer", "end")

    def __init__(self, key, node: dict, parent):
        self.key = key
        self.glyph: str = node["glyph"]
        self.text: str = node["text"]
        self.meta: dict = dict(node["meta"])
        self.parent = parent
        self.depth: int = node["depth"]
        self.index: int = node["source_line"] - 1
        self.body = ""          # the line without its terminator
        self.trailer: list[str] = []  # the non-node lines after it, bodies
        self.end: list[str] = []      # the blank lines that close its subtree

    def values(self) -> tuple:
        return (self.glyph, self.text, self.meta)

    def indent(self) -> str:
        return self.body[: len(self.body) - len(self.body.lstrip(" \t"))]


class Doc:
    """One side of a WBS.md: its rows in line order, and the lines around them.

    `kids` maps a parent key (None: the top level) to its children's keys in
    line order. Each row's `trailer` is the non-node lines after its line, up
    to the next node line (prose, a fenced block, directives). Blank lines at
    the end of a trailer that the next row does not nest under (the next row
    is no deeper, or there is none) close a subtree instead: they are the
    `end` of the outermost row they close, and are written after that row's
    subtree. So a section's closing blank line stays after the section when
    rows are appended to it, moved out of it or deleted from it (#1365)."""

    def __init__(self, text: str | None, where: str):
        text = text or ""
        self.where = where
        self.tree = _parse(text)
        bodies, self.eol, self.open_end = _split_lines(text)
        self.rows: list[Row] = []
        self.by_key: dict = {}
        self.kids: dict = {}
        self._walk(self.tree, None, Counter())
        self.rows.sort(key=lambda r: r.index)
        starts = [r.index for r in self.rows] + [len(bodies)]
        self.preamble = bodies[: starts[0]]
        for row, nxt in zip(self.rows, starts[1:]):
            row.body = bodies[row.index]
            row.trailer = bodies[row.index + 1 : nxt]
        self._split_ends()

    def _split_ends(self) -> None:
        for i, row in enumerate(self.rows):
            nxt = self.rows[i + 1].depth if i + 1 < len(self.rows) else 0
            if row.depth < nxt:
                continue  # the next row nests under it: the trailer leads its children
            k = len(row.trailer)
            while k and not row.trailer[k - 1].strip():
                k -= 1
            if k == len(row.trailer):
                continue
            closer = row
            while closer.parent is not None and self.by_key[closer.parent].depth >= nxt:
                closer = self.by_key[closer.parent]
            closer.end = row.trailer[k:]
            row.trailer = row.trailer[:k]

    def _walk(self, parent: dict, parent_key, seen: Counter) -> None:
        for node in parent.get("children", []):
            issue = node["meta"].get("issue")
            if isinstance(issue, str) and issue:
                key = ("issue", issue)
                if key in self.by_key:
                    raise Refusal(f"{issue} is on two rows {self.where}")
            else:
                seen[(parent_key, node["text"])] += 1
                key = ("row", parent_key, node["text"], seen[(parent_key, node["text"])])
            row = Row(key, node, parent_key)
            self.rows.append(row)
            self.by_key[key] = row
            self.kids.setdefault(parent_key, []).append(key)
            self._walk(node, key, seen)


def _parse(text: str) -> dict:
    # parse_text reports an unclosed fence on stderr; the CLI's stderr is for
    # its own errors, and the merged text is checked by new_warnings instead.
    with contextlib.redirect_stderr(io.StringIO()):
        return wbs_parser.parse_text(text)


# The characters other than \n and \r at which str.splitlines (and so
# wbs-parser.py) ends a line: VT, FF, FS, GS, RS, NEL, LINE and PARAGRAPH SEPARATOR.
_SEPARATORS = "\x0b\x0c\x1c\x1d\x1e\x85\N{LINE SEPARATOR}\N{PARAGRAPH SEPARATOR}"
_EOL_RE = re.compile(r"(\r\n|\n|\r)")


def _split_lines(text: str, parser_lines: bool = True) -> tuple[list[str], str | None, bool]:
    """The lines' bodies, their dominant line ending, and whether the last
    line lacks a terminator. A line ends only at \\r\\n, \\n or \\r; every
    other character stays in its line, so a merged text never splits one.

    With `parser_lines` (a WBS.md), the bodies are counted as wbs-parser.py
    counts lines (str.splitlines), so its source_line numbers index them: a
    piece the parser ends at one of _SEPARATORS keeps that character as the
    last of its body, and _join writes no line ending after it. Without (a
    register), the text is split at the three line endings alone."""
    if parser_lines:
        lines = text.splitlines(keepends=True)
    else:
        parts = _EOL_RE.split(text)
        lines = [b + t for b, t in zip(parts[0::2], parts[1::2] + [""]) if b + t]
    terms = [next((t for t in ("\r\n", "\n", "\r") if line.endswith(t)), "") for line in lines]
    bodies = [line[: len(line) - len(t)] for line, t in zip(lines, terms)]
    open_end = bool(lines) and not terms[-1] and not _continued(bodies[-1])
    return bodies, _dominant(terms), open_end


def _continued(body: str) -> bool:
    """Whether a body ends at one of _SEPARATORS (no line ending follows it)."""
    return body[-1:] != "" and body[-1:] in _SEPARATORS


def _dominant(terms: list[str]) -> str | None:
    """The most common line ending (ties: the first seen), or None for none."""
    counts = Counter(t for t in terms if t in ("\r\n", "\n", "\r"))
    if not counts:
        return None
    best = max(counts.values())
    return next(t for t in terms if counts.get(t) == best)


def read_wbs(text: str | None, where: str) -> Doc:
    """One side's rows; `where` is how a refusal names the side (`here`,
    `on <theirs>`, `in the merge base`). An absent side is an empty document."""
    return Doc(text, where)


def key_text(key) -> str | None:
    """An entry key as text: the issue id, or `row '<text>' #<n> under <parent>`."""
    if key is None:
        return None
    if key[0] == "issue":
        return key[1]
    return f"row '{key[2]}' #{key[3]} under {key_text(key[1]) or 'top'}"


def _label(key) -> str:
    """An entry as a refusal names it: the issue id, or `row '<text>'`."""
    return key[1] if key[0] == "issue" else f"row '{key[2]}'"


# ------------------------------------------------------------ value merging

_NO_ROW = object()  # the base side of a row the base does not have

# Value groups, each merged as one value (operator answer 2a: `mr` travels
# with the status). Every other meta key is a group of its own.
GROUPS: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("status", ("glyph", "status_src", "mr")),
    ("est", ("est", "est_src")),
    ("tok", ("tok", "tok_src")),
    ("text", ("text",)),
    ("depends_on", ("depends_on",)),
)
_GROUPED = frozenset(f for _name, fields in GROUPS for f in fields)

# Further-along status wins: done and dropped, then in progress, then open.
STATUS_RANK = {"x": 3, "-": 3, "~": 2, " ": 1}
# Equal glyphs: the status_src that wins (operator answer 2b); None is absent.
STATUS_SRC_RANK = {"tracker": 3, "checklist": 2, "mr": 1, None: 0}


def _get(row: Row, field: str):
    if field == "glyph":
        return row.glyph
    if field == "text":
        return row.text
    return row.meta.get(field)


def _show(field: str, value) -> str:
    if value is None or value is _NO_ROW:
        return "(none)"
    if field == "glyph":
        return f"'[{value}]'"
    if isinstance(value, list):
        return "'[" + ", ".join(str(v) for v in value) + "]'"
    return f"'{value}'"


def _contested(key, fields, vb, vo, vt, theirs, field=None) -> Refusal:
    """`<entry> <key>: '<ours>' here, '<theirs>' on <T> (merge base: '<base>')`,
    for `field`, else the group's first field the two sides differ in."""
    if field is None:
        field = next(f for f, a, b in zip(fields, vo, vt) if a != b)
    i = fields.index(field)
    base = _NO_ROW if vb is _NO_ROW else vb[i]
    name = "status" if field == "glyph" else field
    return Refusal(
        f"{_label(key)} {name}: {_show(field, vo[i])} here, "
        f"{_show(field, vt[i])} on {theirs} (merge base: {_show(field, base)})"
    )


def _rule_status(key, fields, vb, vo, vt, theirs):
    go, so, gt, st = vo[0], vo[1], vt[0], vt[1]
    if go != gt:
        ro, rt = STATUS_RANK.get(go), STATUS_RANK.get(gt)
        if ro is None or rt is None or ro == rt:
            raise _contested(key, fields, vb, vo, vt, theirs, "glyph")
        return vo if ro > rt else vt
    if so != st:
        known = all((v is None or isinstance(v, str)) and v in STATUS_SRC_RANK
                    for v in (so, st))
        if not known:
            raise _contested(key, fields, vb, vo, vt, theirs, "status_src")
        return vo if STATUS_SRC_RANK[so] > STATUS_SRC_RANK[st] else vt
    raise _contested(key, fields, vb, vo, vt, theirs, "mr")


def _rule_text(key, fields, vb, vo, vt, theirs):
    # A title equal to the row's issue id is the placeholder; the other wins.
    if key[0] == "issue":
        if vo[0] == key[1]:
            return vt
        if vt[0] == key[1]:
            return vo
    raise _contested(key, fields, vb, vo, vt, theirs)


def _natural(entry: str) -> list:
    """Sort key: each digit run compares as a number (Issue-4 < Issue-10)."""
    return [int(p) if i % 2 else p for i, p in enumerate(re.split(r"([0-9]+)", entry))]


def _rule_depends_on(key, fields, vb, vo, vt, theirs):
    as_list = wbs_parser.as_list
    base = [] if vb is _NO_ROW else [str(e) for e in as_list(vb[0])]
    ours = [str(e) for e in as_list(vo[0])]
    other = [str(e) for e in as_list(vt[0])]
    kept = [e for e in dict.fromkeys(base) if e in ours and e in other]
    added = sorted({e for e in ours + other if e not in base}, key=_natural)
    merged = list(dict.fromkeys(kept + added))
    if not merged:
        return (None,)
    return (merged[0],) if len(merged) == 1 else (merged,)


_RULES = {
    "status": _rule_status,
    "text": _rule_text,
    "depends_on": _rule_depends_on,
}


def _unset(value: tuple) -> bool:
    """Whether a side holds none of a group's fields."""
    return all(v is None for v in value)


def _pick(vb, vo, vt, contested):
    """A value merged three-way: equal sides, else the side that changed it
    from the base, else contested() (a base that is _NO_ROW equals neither)."""
    if vo == vt:
        return vo
    if vb == vo:
        return vt
    if vb == vt:
        return vo
    return contested()


def merge_row(key, rb: Row | None, ro: Row, rt: Row, theirs: str) -> tuple[dict, Row | None]:
    """The merged values of one entry on both sides: {field: value}, with
    `glyph`, `text` and every meta key (None for absent); and the side whose
    real title the text rule picked over the other side's placeholder, or
    None. Raises Refusal."""
    extra: list[str] = []
    for row in (ro, rt, rb):
        if row is not None:
            extra += [k for k in row.meta if k not in _GROUPED and k not in extra]
    merged: dict = {}
    real = None

    def contested(name, fields, vb, vo, vt):
        nonlocal real
        rule = _RULES.get(name)
        if rule is None:
            raise _contested(key, fields, vb, vo, vt, theirs)
        value = rule(key, fields, vb, vo, vt, theirs)
        if rule is _rule_text:
            real = ro if value is vo else rt
        return value

    for name, fields in GROUPS + tuple((k, (k,)) for k in extra):
        vo = tuple(_get(ro, f) for f in fields)
        vt = tuple(_get(rt, f) for f in fields)
        diff = [i for i, (a, b) in enumerate(zip(vo, vt)) if a != b]
        if rb is not None:
            vb = tuple(_get(rb, f) for f in fields)
        elif _unset(vo) or _unset(vt):
            # A row both sides added: a group only one side holds is that side's
            # change ("a value only one side changed is taken"), so it is taken.
            vb = vo if _unset(vo) else vt
        elif len(diff) == 1 and None in (vo[diff[0]], vt[diff[0]]):
            # Its other fields equal, a field only one side holds is taken too.
            vb = vo if vo[diff[0]] is None else vt
        else:
            vb = _NO_ROW  # both sides hold it: different values are contested
        value = _pick(vb, vo, vt, lambda: contested(name, fields, vb, vo, vt))
        merged.update(zip(fields, value))
    return merged, real


def _merged_meta(merged: dict, body: Row, other: Row | None) -> dict:
    """The merged meta in the body side's key order, then the other side's."""
    meta: dict = {}
    for row in (body, other):
        if row is None:
            continue
        for k in row.meta:
            if k not in meta and merged.get(k) is not None:
                meta[k] = merged[k]
    return meta


def _check_same_text(B: Doc, O: Doc, T: Doc, theirs: str) -> None:
    """Rows without an issue are keyed by their same-text count, so a side that
    added or deleted one of them shifts the others' keys. Refuse when one side
    changed how many rows of a text a parent has and the other edited one."""
    def groups(doc: Doc) -> dict:
        out: dict = {}
        for row in doc.rows:
            if row.key[0] == "row":
                out.setdefault(row.key[1:3], []).append(row.key)
        return out

    gb, go, gt = groups(B), groups(O), groups(T)
    for g in dict.fromkeys(list(go) + list(gt) + list(gb)):
        nb = len(gb.get(g, ()))
        for counted, edited, here, there in ((go, T, "here", f"on {theirs}"),
                                             (gt, O, f"on {theirs}", "here")):
            if len(counted.get(g, ())) == nb:
                continue
            if any(k in edited.by_key and k in B.by_key
                   and edited.by_key[k].values() != B.by_key[k].values()
                   for k in gb.get(g, ())):
                raise Refusal(
                    f"row '{g[1]}': rows of that text under one parent were "
                    f"added or deleted {here} and edited {there}"
                )


# --------------------------------------------------------------- placement

class MergeBug(RuntimeError):
    """The merged text does not re-parse to the computed rows: exit 2."""


class Placed:
    """One merged row: its values, parent, trailer and end, and the sides whose
    line may carry it, as (row, other side's row or None, side doc) in order of
    preference (the first whose indentation fits the merged depth is used)."""

    __slots__ = ("values", "parent", "sides", "trailer", "end")

    def __init__(self, values, parent, sides, trailer, end):
        self.values, self.parent = values, parent
        self.sides, self.trailer, self.end = sides, trailer, end


def _whole(vb, vo, vt, refusal):
    """A value merged whole, three-way (vb _NO_ROW: added on both sides)."""
    def contested():
        raise refusal()
    return _pick(vb, vo, vt, contested)


def _parent_name(key):
    """A parent as a refusal shows it: its issue id or its text; None at the top."""
    if key is None or key is _NO_ROW:
        return None
    return key[1] if key[0] == "issue" else key[2]


def _row_values(row: Row) -> dict:
    return {"glyph": row.glyph, "text": row.text, **row.meta}


def _same_row(rb: Row, row: Row) -> bool:
    """Unchanged in every group, its parent and its trailer."""
    return (rb.values() == row.values() and rb.parent == row.parent
            and rb.trailer == row.trailer and rb.end == row.end)


def _parent(key, rb, ro: Row, rt: Row, real, O: Doc, T: Doc, theirs: str):
    """The merged parent of a row both sides hold, and its candidate sides.
    `real`: the side whose real title merge_row picked, or None."""
    both = [(ro, rt, O), (rt, ro, T)]
    po, pt = ro.parent, rt.parent
    if po == pt:
        return po, both
    pb = _NO_ROW if rb is None else rb.parent
    if pb == po:
        return pt, both[1:]
    if pb == pt:
        return po, both[:1]
    if real is not None:  # the row stays under its epic
        return real.parent, both[:1] if real is ro else both[1:]
    raise Refusal(
        f"{_label(key)} parent: {_show('parent', _parent_name(po))} here, "
        f"{_show('parent', _parent_name(pt))} on {theirs} "
        f"(merge base: {_show('parent', _parent_name(pb))})"
    )


def _place(B: Doc, O: Doc, T: Doc, theirs: str) -> dict:
    """Every merged row (key -> Placed), in ours' then theirs' line order.

    A row on both sides merges its values (merge_row), its parent, its
    trailer and its end. A row on one side only is kept when the base lacks
    it (added), dropped when the other side deleted it and this side left it
    unchanged, and refused when this side changed it. Rows deleted on both
    sides are gone. A dropped row with a merged row under it refuses."""
    placed: dict = {}
    dropped: set = set()
    keys = dict.fromkeys([r.key for r in O.rows] + [r.key for r in T.rows])
    for key in keys:
        rb, ro, rt = B.by_key.get(key), O.by_key.get(key), T.by_key.get(key)
        if ro is not None and rt is not None:
            values, real = merge_row(key, rb, ro, rt, theirs)
            parent, sides = _parent(key, rb, ro, rt, real, O, T, theirs)

            def lines_after(key=key):
                return Refusal(f"the lines after {_label(key)} differ on both sides")

            trailer = _whole(_NO_ROW if rb is None else rb.trailer,
                             ro.trailer, rt.trailer, lines_after)
            end = _whole(_NO_ROW if rb is None else rb.end, ro.end, rt.end, lines_after)
            placed[key] = Placed(values, parent, sides, trailer, end)
            continue
        row, doc = (ro, O) if ro is not None else (rt, T)
        if rb is not None:
            if _same_row(rb, row):
                dropped.add(key)
                continue
            if row is ro:
                raise Refusal(f"{_label(key)} is changed here and deleted on {theirs}")
            raise Refusal(f"{_label(key)} is deleted here and changed on {theirs}")
        placed[key] = Placed(_row_values(row), row.parent, [(row, None, doc)],
                             row.trailer, row.end)
    for p in placed.values():
        if p.parent in dropped:
            raise Refusal(
                f"{_label(p.parent)} is deleted on one side and has a new row under it"
            )
    return placed


def _share_trailers(B: Doc, O: Doc, T: Doc, placed: dict, theirs: str) -> None:
    """Lines that both sides moved from the end of one base row's trailer to
    the end of rows each side added (each side appended its rows after that
    row, and the lines stayed after the last of them) are written once, after
    the last of those rows in the merged order: they are cut from the end of
    every earlier carrier's trailer. A carrier is an added row whose trailer
    holds one of those lines. A carrier whose trailer does not end with them
    all (a side changed them), more than one carrier on one side, carriers
    that are not one run of added rows under one parent, or an earlier carrier
    with a row under it, refuse."""
    kids: dict = {}
    for key, p in placed.items():
        kids.setdefault(p.parent, set()).add(key)
    for rb in B.rows:
        ro, rt = O.by_key.get(rb.key), T.by_key.get(rb.key)
        if ro is None or rt is None or ro.trailer != rt.trailer:
            continue
        n = len(ro.trailer)
        moved = rb.trailer[n:]
        if rb.trailer[:n] != ro.trailer or not any(s.strip() for s in moved):
            continue
        lines = {s for s in moved if s.strip()}
        carriers = [k for k, p in placed.items()
                    if k not in B.by_key and any(s in lines for s in p.trailer)]
        if len(carriers) < 2:
            continue
        if any(placed[k].trailer[len(placed[k].trailer) - len(moved):] != moved
               for k in carriers):
            raise Refusal(f"the lines after {_label(rb.key)} moved to rows added on both "
                          "sides and were changed")
        for side, where in ((O, "here"), (T, f"on {theirs}")):
            if sum(k in side.by_key for k in carriers) > 1:
                raise Refusal(f"the lines after {_label(rb.key)} moved to more than one "
                              f"row added {where}")
        refusal = Refusal(f"the lines after {_label(rb.key)} moved to rows added on both "
                          "sides that are not next to each other")
        parent = placed[carriers[0]].parent
        if any(placed[k].parent != parent for k in carriers):
            raise refusal
        order = weave(kids[parent], B.kids.get(parent, []), O.kids.get(parent, []),
                      T.kids.get(parent, []))
        at = sorted(order.index(k) for k in carriers)
        if (any(k in B.by_key for k in order[at[0]: at[-1] + 1])
                or any(kids.get(order[i]) for i in at[:-1])):
            raise refusal
        for i in at[:-1]:
            p = placed[order[i]]
            p.trailer = p.trailer[: len(p.trailer) - len(moved)]


def _kept_order(side: list, base: list) -> bool:
    shared = set(side) & set(base)
    return [k for k in side if k in shared] == [k for k in base if k in shared]


def _unmoved(side: list, base: list) -> set:
    """The entries of `side` (a reordering of `base`) on one longest common
    subsequence of the two: the entries that side did not move. Ties keep the
    earlier base entry, so the set depends on that side and the base alone."""
    n, m = len(base), len(side)
    best = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n - 1, -1, -1):
        for j in range(m - 1, -1, -1):
            best[i][j] = (best[i + 1][j + 1] + 1 if base[i] == side[j]
                          else max(best[i + 1][j], best[i][j + 1]))
    kept: set = set()
    i = j = 0
    while i < n and j < m:
        if base[i] == side[j]:
            kept.add(base[i])
            i, j = i + 1, j + 1
        elif best[i + 1][j] >= best[i][j + 1]:
            i += 1
        else:
            j += 1
    return kept


def _both_moves(base: list, ours: list, other: list) -> list | None:
    """The entries on the base and both sides, in the base's order with each
    side's moves applied, or None when both sides moved one entry to different
    places (or the moves chain into a loop). An entry a side moved is one off
    that side's longest common subsequence with the base (_unmoved); it goes
    right after the entry before it on that side (first when there is none),
    wherever that entry ends up, so a row moved after a row the other side
    moved follows it. Entries placed after one entry keep the base's order.
    The result is the same whichever side is ours."""
    common = set(base) & set(ours) & set(other)
    b = [k for k in base if k in common]
    after: dict = {}
    for side in (ours, other):
        s = [k for k in side if k in common]
        kept = _unmoved(s, b)
        for i, k in enumerate(s):
            if k in kept:
                continue
            prev = s[i - 1] if i else None
            if after.get(k, prev) != prev:
                return None                  # moved to two places
            after[k] = prev
    kids: dict = {}
    for k in b:
        if k in after:
            kids.setdefault(after[k], []).append(k)
    out: list = []

    def emit(prev) -> None:
        for k in kids.get(prev, ()):
            out.append(k)
            emit(k)

    emit(None)
    for k in b:
        if k not in after:
            out.append(k)
            emit(k)
    return out if len(out) == len(b) else None


def weave(keys: set, base: list, ours: list, other: list) -> list:
    """The merged order of one parent's children `keys`.

    If theirs kept the base's relative order of the entries it shares with
    the base, ours is primary; else if ours kept it, theirs is primary. Else
    both sides reordered: the primary sequence is the entries all three hold,
    with both sides' moves applied (_both_moves), then ours, then theirs; when
    both sides moved one entry to different places, ours is primary (the next
    `wbs update` order pass sorts the set again). The result is the primary
    sequence, with each entry it lacks inserted after its nearest preceding
    entry in the next sequence (first when there is none), past any entries
    that sequence lacks there, so that rows both sides appended after one row
    come out contiguous, ours then theirs."""
    if _kept_order(other, base):
        seqs = [ours, other]
    elif _kept_order(ours, base):
        seqs = [other, ours]
    else:
        both = _both_moves(base, ours, other)
        seqs = [ours, other] if both is None else [both, ours, other]
    res = [k for k in seqs[0] if k in keys]
    for second in seqs[1:]:
        in_second = set(second)
        for i, k in enumerate(second):
            if k not in keys or k in res:
                continue
            pos = 0
            for j in range(i - 1, -1, -1):
                if second[j] in res:
                    pos = res.index(second[j]) + 1
                    break
            while pos < len(res) and res[pos] not in in_second:
                pos += 1
            res.insert(pos, k)
    if set(res) != keys:
        raise MergeBug(f"weave lost {sorted(map(key_text, keys - set(res)))}")
    return res


def _layout(B: Doc, O: Doc, T: Doc, placed: dict):
    """The merged row lines (bodies) and the rows the merged text must parse
    to: {key: (glyph, text, meta, parent)}. Rows are placed only by these
    rules; the parser's order pass is never run on the result.

    Each row is written as its line, its trailer, its children (in the weave
    order), then its end. A row's line comes from the first candidate side
    whose line for the row's parent sits at the parent's merged depth, so
    the row's own indentation is right; with none, it refuses (`would change
    depth`)."""
    kids: dict = {}
    for key, p in placed.items():
        kids.setdefault(p.parent, set()).add(key)
    depth: dict = {}
    expect: dict = {}
    out: list[str] = []

    def visit(parent) -> None:
        order = weave(kids.get(parent, set()), B.kids.get(parent, []),
                      O.kids.get(parent, []), T.kids.get(parent, []))
        for key in order:
            p = placed[key]
            fit = next(((row, other) for row, other, doc in p.sides
                        if parent is None or doc.by_key[parent].depth == depth[parent]),
                       None)
            if fit is None:
                raise Refusal(f"{_label(key)} would change depth")
            body, other = fit
            depth[key] = body.depth
            line, meta = _row_body(p.values, body, other)
            expect[key] = (p.values["glyph"], p.values["text"], meta, parent)
            out.append(line)
            out.extend(p.trailer)
            visit(key)
            out.extend(p.end)

    visit(None)
    for key, p in placed.items():
        if key not in expect:  # a cycle: each row moved under the other
            raise Refusal(
                f"{_label(key)} parent: it would be placed under its own row "
                f"('{_parent_name(p.parent)}')"
            )
    return out, expect


def _post_check(text: str, expect: dict) -> Doc:
    """The merged text re-parses to exactly the computed rows, or MergeBug;
    returns the re-parsed document."""
    try:
        got = Doc(text, "in the merged file")
    except Refusal as r:
        raise MergeBug(r.detail) from None
    if set(got.by_key) != set(expect):
        diff = set(got.by_key) ^ set(expect)
        raise MergeBug(f"merged rows differ: {sorted(map(key_text, diff))}")
    for key, row in got.by_key.items():
        if (row.glyph, row.text, row.meta, row.parent) != expect[key]:
            raise MergeBug(f"merged row {key_text(key)} re-parses differently")
    return got


# --------------------------------------------------------------- rendering

def render_row(line: str, glyph: str, text: str, meta: dict) -> str:
    """`line` (one node line, with or without its terminator) carrying the
    given values: parsed as a one-line document whose node's glyph, text and
    meta are set, then rendered by wbs-parser.py's render_document. The line
    keeps its terminator, and is kept verbatim, glyph-patched, spliced or
    regenerated (U2)."""
    doc = wbs_parser.parse_text(line)
    nodes = doc["children"]
    if len(nodes) != 1 or nodes[0]["children"]:
        raise ValueError(f"render_row: not one node line: {line!r}")
    node = nodes[0]
    node["glyph"] = glyph
    node["text"] = text
    node["meta"] = meta
    out = wbs_parser.render_document(doc)
    if len(out.splitlines()) != 1:
        raise ValueError(f"render_row: rendered more than one line: {out!r}")
    return out


def _row_body(merged: dict, body: Row, other: Row | None) -> tuple[str, dict]:
    """The merged row's line (no terminator) and its meta. A side's line that
    already holds the merged values at the body side's indentation is kept
    verbatim; else the body side's line is re-rendered."""
    meta = _merged_meta(merged, body, other)
    values = (merged["glyph"], merged["text"], meta)
    for row in (body, other):
        if row is not None and row.values() == values and row.indent() == body.indent():
            return row.body, meta  # verbatim: that side's line already holds it
    # A body that ends at one of _SEPARATORS is rendered without it, then given it back.
    tail = body.body[-1:] if _continued(body.body) else ""
    line = body.body[: len(body.body) - len(tail)]
    return wbs_parser._body(render_row(line + "\n", *values)) + tail, meta


def _eol_name(eol: str) -> str:
    return {"\r\n": "CRLF", "\n": "LF", "\r": "CR"}[eol]


def _eol(B, O, T, theirs: str) -> str:
    """The merged text's line ending: the sides' dominant one (ours, theirs,
    the base, else LF); ours and theirs that disagree refuse."""
    if O.eol and T.eol and O.eol != T.eol:
        raise Refusal(
            f"line endings differ: {_eol_name(O.eol)} here, {_eol_name(T.eol)} on {theirs}"
        )
    return O.eol or T.eol or B.eol or "\n"


def _join(out: list[str], eol: str, open_end: bool) -> str:
    """The bodies, each terminated by `eol` (a body that ends at one of
    _SEPARATORS by nothing: the line goes on); the last one not, if `open_end`."""
    text = "".join(line if _continued(line) else line + eol for line in out)
    if out and open_end and not _continued(out[-1]):
        text = text[: -len(eol)]
    return text


# ------------------------------------------------------------------- WBS

def _warnings(tree: dict) -> list[str]:
    found = wbs_parser.collect_parse_warnings(tree) + list(tree["exclusion_warnings"])
    return [re.sub(r"^line [0-9]+: ", "", w) for w in found]


def new_warnings(merged: dict, o: dict, t: dict) -> list[str]:
    """Every parse warning (collect_parse_warnings plus exclusion_warnings,
    line prefixes stripped) of the parsed `merged` that neither parsed side
    has, once each, in line order."""
    seen = set(_warnings(o)) | set(_warnings(t))
    return list(dict.fromkeys(w for w in _warnings(merged) if w not in seen))


def merge_wbs(b: str | None, o: str | None, t: str | None, theirs: str) -> str:
    """The merged WBS.md text of one path. An absent side (None) is an empty
    document, so a file added or deleted on one side is all rows added or
    deleted there; only the CLI passes one, since the sync leaves a path
    absent on either side to git. Raises Refusal; MergeBug when the result
    would not re-parse to the computed rows."""
    O = Doc(o, "here")
    T = Doc(t, f"on {theirs}")
    B = Doc(b, "in the merge base")
    eol = _eol(B, O, T, theirs)
    _check_same_text(B, O, T, theirs)
    preamble = _whole(B.preamble, O.preamble, T.preamble, lambda: Refusal(
        "the text before the first row differs on both sides"))
    placed = _place(B, O, T, theirs)
    _share_trailers(B, O, T, placed, theirs)
    rows, expect = _layout(B, O, T, placed)
    text = _join(list(preamble) + rows, eol, (O if o else T).open_end)
    added = new_warnings(_post_check(text, expect).tree, O.tree, T.tree)
    if added:
        raise Refusal(f"the merged file would add the parser warning: {added[0]}")
    return text


# -------------------------------------------------------------- ownership

@functools.cache
def _estimate():
    """wbs-estimate.py, loaded once from this directory: its record reader
    (_parse), Record.text() and leaf identities are the only ones there are."""
    return _load("_devdoc_merge_wbs_estimate", "wbs-estimate.py")


def _read_record(data: bytes | None, path: str, where: str) -> dict:
    """One side's entries {(identity, key): (value, src)}; an absent side has
    none. A side wbs-estimate.py's reader refuses refuses the merge."""
    if data is None:
        return {}
    try:
        return _estimate()._parse(data)
    except ValueError as e:
        raise Refusal(f"{path} is unreadable {where} ({e})") from None


def _row_finder(text: str | None):
    """identity -> the one node of that identity in this WBS.md, else None
    (no row, or more than one: reconcile's 'no single node matches it').
    The file is indexed at the first lookup."""
    @functools.cache
    def index():
        return _estimate().index_leaves(_parse(text or ""))

    def row(identity):
        nodes = index().get(identity, [])
        return nodes[0] if len(nodes) == 1 else None
    return row


def _matches(node, key: str, entry) -> bool:
    """Whether a record entry (value, src) is what its row holds: meta[key]
    and meta[key_src]."""
    if node is None or entry is None:
        return False
    meta = node.get("meta", {})
    return (meta.get(key), meta.get(wbs_parser.PROVENANCE_KEYS[key])) == tuple(entry)


def _vs(entry) -> str:
    return "(none)" if entry is None else f"'{entry[0]}/{entry[1]}'"


def merge_ownership(path: str, b, o, t, wbs_b: str | None, wbs_o: str | None,
                    wbs_t: str | None, wbs_merged: str | None, theirs: str) -> str:
    """The merged WBS-ownership.jsonl of one path, as Record.text() (sorted,
    LF, its header). b, o and t are the record sides (bytes; None:
    absent, no entries); wbs_* are the WBS.md beside it on each side and in
    the merge (None: absent).

    Each entry (identity, key) merges three-way: a change on one side is
    taken; both sides changed to different values takes the side whose
    (value, src) equals the merged row's (meta[key], meta[key_src]), and
    refuses when neither does; deleted against changed refuses. Then every
    output entry must match its merged row, or have not matched its row on
    every side it came from, else it refuses. An entry with no single row in
    the merged file is kept as it is: a record is never dropped for a row's
    state (reconcile's orphan rule, Issue-754). Raises Refusal."""
    if wbs_merged is None:
        raise Refusal("the WBS.md beside it is absent in the merged tree")
    E = _estimate()
    RO = _read_record(o, path, "here")
    RT = _read_record(t, path, f"on {theirs}")
    RB = _read_record(b, path, "in the merge base")
    row_o, row_t, row_m = _row_finder(wbs_o), _row_finder(wbs_t), _row_finder(wbs_merged)
    merged: dict = {}
    for k in sorted(set(RO) | set(RT), key=E._entry_sort_key):
        identity, key = k
        vb, vo, vt = RB.get(k), RO.get(k), RT.get(k)
        name = f"record {E._label(identity)} {key}"

        def contested():
            if vo is None:
                raise Refusal(f"{name} is deleted here and changed on {theirs}")
            if vt is None:
                raise Refusal(f"{name} is changed here and deleted on {theirs}")
            node = row_m(identity)
            mo, mt = _matches(node, key, vo), _matches(node, key, vt)
            if mo == mt:
                raise Refusal(f"{name}: {_vs(vo)} here, {_vs(vt)} on {theirs} "
                              f"(merge base: {_vs(vb)})")
            return vo if mo else vt
        value = _pick(vb, vo, vt, contested)
        if value is None:
            continue
        merged[k] = value
        node = row_m(identity)
        if node is None or _matches(node, key, value):
            continue  # no single row (kept as reconcile keeps it), or it matches
        came = [row for row, side in ((row_o, RO), (row_t, RT)) if side.get(k) == value]
        if not any(_matches(row(identity), key, value) for row in came):
            continue  # it did not match its row on every side it came from
        raise Refusal(f"{name} would no longer match its row")
    return E.Record(path, "ok", None, merged).text()


# --------------------------------------------------------------- potholes

class Section:
    """One `## ` section of a pothole register side: its heading, its lead
    lines (before the first entry), its `- ` entries and its tail lines
    (after the last entry). A section with no entries keeps its closing blank
    lines as its tail, so an entry added to it sits before them."""

    __slots__ = ("heading", "lead", "entries", "tail")

    def __init__(self, heading: str, lines: list[str], where: str):
        self.heading = heading
        first = next((i for i, s in enumerate(lines) if s.startswith("- ")), None)
        if first is None:
            k = len(lines)
            while k and not lines[k - 1].strip():
                k -= 1
            self.lead, self.entries, self.tail = lines[:k], [], lines[k:]
            return
        last = max(i for i, s in enumerate(lines) if s.startswith("- "))
        if any(not s.startswith("- ") for s in lines[first:last]):
            raise Refusal(f"a line between entries of '{heading}' is not an entry")
        self.lead, self.entries, self.tail = lines[:first], lines[first:last + 1], lines[last + 1:]
        if len(set(self.entries)) != len(self.entries):
            dup = next(s for s in self.entries if self.entries.count(s) > 1)
            raise Refusal(f"the entry '{dup}' is twice in '{heading}' {where}")


class Register:
    """One side of a pothole register: the preamble (the lines before the
    first `## `), then its sections by heading, in line order."""

    def __init__(self, text: str | None, where: str):
        bodies, self.eol, self.open_end = _split_lines(text or "", parser_lines=False)
        starts = [i for i, s in enumerate(bodies) if s.startswith("## ")]
        self.preamble = bodies[: starts[0] if starts else len(bodies)]
        self.sections: dict = {}
        self.order: list[str] = []
        for i, start in enumerate(starts):
            heading = bodies[start]
            if heading in self.sections:
                raise Refusal(f"the section '{heading}' is twice {where}")
            end = starts[i + 1] if i + 1 < len(starts) else len(bodies)
            self.sections[heading] = Section(heading, bodies[start + 1 : end], where)
            self.order.append(heading)


def _cite(line: str, cite_re) -> tuple[str, list[str]] | None:
    """(body, tokens) of an entry line: the text before its citation tail and
    the tail's tokens (potholes_cite_tokens' reading: the tail, from cite_re,
    is `(<tok>; <tok>).`). None when the line has no well-formed tail."""
    m = cite_re.search(line)
    if m is None:
        return None
    inner = m.group(0).strip()[1:-2]
    return line[: m.start()], inner.split("; ")


def _fold(tokens) -> set:
    return {t.lower() for t in tokens}


def _tok_text(tokens: list[str]) -> str:
    return "; ".join(tokens)


_WORD_RE = re.compile(r"\s+|\w+|[^\w\s]")


def _edits(base: list[str], side: list[str]) -> list[tuple[int, int, tuple]]:
    """One side's edits against the base tokens: (i1, i2, replacement)."""
    sm = difflib.SequenceMatcher(None, base, side, autojunk=False)
    return [(i1, i2, tuple(side[j1:j2]))
            for op, i1, i2, j1, j2 in sm.get_opcodes() if op != "equal"]


def _overlap(a, b) -> bool:
    (a1, a2, _), (b1, b2, _) = a, b
    if a1 == a2 and b1 == b2:
        return False                 # two insertions: both kept (same point: ours first)
    if a1 == a2:
        return b1 < a1 < b2          # an insertion inside the other's range
    if b1 == b2:
        return a1 < b1 < a2
    return a1 < b2 and b1 < a2


def _merge_words(base: str, ours: str, other: str, refusal) -> str:
    """The three-way word-level merge of an entry body changed on both sides.
    Tokens are `\\s+|\\w+|[^\\w\\s]`; each side's edits are SequenceMatcher
    opcodes against the base (autojunk off: no token is ever junk). Edits that
    do not overlap are all applied; two insertions at one point are kept, ours
    then theirs, once when equal; an identical edit on both sides once; any
    other overlap refuses."""
    tb = _WORD_RE.findall(base)
    eo = _edits(tb, _WORD_RE.findall(ours))
    et = _edits(tb, _WORD_RE.findall(other))
    edits = list(eo)
    for e in et:
        if e in eo:
            continue                 # the same edit on both sides, applied once
        if any(_overlap(e, f) for f in eo):
            raise refusal()
        edits.append(e)
    # Ours before theirs at one insertion point: sort is stable on the key.
    edits.sort(key=lambda e: (e[0], e[1] != e[0]))
    out: list[str] = []
    pos = 0
    for i1, i2, repl in edits:
        out.extend(tb[pos:i1])
        out.extend(repl)
        pos = max(pos, i2)
    out.extend(tb[pos:])
    return "".join(out)


def _match(sec_b: list[str], sec: list[str], cite_re, theirs_where: str) -> dict:
    """Each base entry's line on one side: itself when equal, else the one
    line not in the base whose citation tokens are a superset of its own
    (case-insensitive), else None (deleted). Two or more candidates, or one
    line claimed by two base entries, refuse."""
    base_set, side_set = set(sec_b), set(sec)
    new = [s for s in sec if s not in base_set]
    cites = {s: _cite(s, cite_re) for s in new}
    found: dict = {}
    claimed: dict = {}
    for e in sec_b:
        if e in side_set:
            found[e] = e
            continue
        ce = _cite(e, cite_re)
        if ce is None:
            found[e] = None          # no citation: matched by equality only
            continue
        want = _fold(ce[1])
        cands = [s for s in new if cites[s] is not None and want <= _fold(cites[s][1])]
        if len(cands) > 1 or (cands and cands[0] in claimed):
            raise Refusal(f"the entry cited ({_tok_text(ce[1])}) cannot be matched {theirs_where}")
        found[e] = cands[0] if cands else None
        if cands:
            claimed[cands[0]] = e
    return found


def _merge_entry(e: str, vo: str, vt: str, cite_re) -> str:
    cb, co, ct = _cite(e, cite_re), _cite(vo, cite_re), _cite(vt, cite_re)
    tokens = cb[1]
    body = _merge_words(cb[0], co[0], ct[0], lambda: Refusal(
        f"the entry cited ({_tok_text(tokens)}) was rewritten differently on both sides"))
    kept = [k for k in tokens if k.lower() in _fold(co[1]) and k.lower() in _fold(ct[1])]
    cite: list[str] = []
    for k in kept + co[1] + ct[1]:
        if k.lower() not in _fold(cite):
            cite.append(k)
    return f"{body} ({_tok_text(cite)})."


def _merge_section(h: str, sb, so, st, cite_re, theirs: str) -> list[str]:
    """One section's lines (its heading first) when it is on both sides."""
    empty = Section(h, [], "")
    sb = sb or empty
    lead = _whole(sb.lead, so.lead, st.lead, lambda: Refusal(
        f"the lead lines of '{h}' differ on both sides"))
    tail = _whole(sb.tail, so.tail, st.tail, lambda: Refusal(
        f"the tail lines of '{h}' differ on both sides"))
    fo = _match(sb.entries, so.entries, cite_re, "here")
    ft = _match(sb.entries, st.entries, cite_re, f"on {theirs}")
    value: dict = {}
    for e in sb.entries:
        vo, vt = fo[e], ft[e]

        def contested():
            if vo is None or vt is None:
                toks = _tok_text(_cite(e, cite_re)[1])
                side = ("deleted here and changed on" if vo is None
                        else "changed here and deleted on")
                raise Refusal(f"the entry cited ({toks}) is {side} {theirs}")
            return _merge_entry(e, vo, vt, cite_re)
        v = _pick(e, vo, vt, contested)
        if v is not None:
            value[("b", e)] = v
    merged_lines = set(value.values())

    def seq(entries: list[str], found: dict) -> list:
        back = {v: e for e, v in found.items() if v is not None}
        return [("b", back[s]) if s in back else ("a", s) for s in entries]

    qo, qt = seq(so.entries, fo), seq(st.entries, ft)
    for _kind, s in qo + qt:
        if _kind == "a" and s not in merged_lines:
            value[("a", s)] = s      # an added line, each distinct line once
    order = weave(set(value), [("b", e) for e in sb.entries], qo, qt)
    return [h] + lead + [value[k] for k in order] + tail


def merge_potholes(b: str | None, o: str | None, t: str | None,
                   cite_re: str, theirs: str) -> str:
    """The merged text of one pothole register. `cite_re` is potholes.sh's
    POTHOLES_CITE_TAIL_RE (Issue-585: the grammar is spelled once). An absent
    side (None) is an empty document.

    The preamble and each section's lead and tail lines merge as whole values:
    a change on one side is taken, different changes on both sides refuse
    naming the section. Sections are keyed by heading and ordered by weave();
    a section deleted on one side and unchanged on the other is dropped,
    deleted against changed refuses. Entries: equal lines are one entry; a base
    entry missing on one side is the one new line there citing a superset of
    its tokens (U4: an amendment keeps every token), else deleted. A change on
    one side is taken; changed on both sides merges word by word
    (_merge_words), the citation the base tokens both kept, then ours' added,
    then theirs', written last. Raises Refusal."""
    rx = re.compile(cite_re)
    O = Register(o, "here")
    T = Register(t, f"on {theirs}")
    B = Register(b, "in the merge base")
    eol = _eol(B, O, T, theirs)
    out = list(_whole(B.preamble, O.preamble, T.preamble, lambda: Refusal(
        "the text before the first section differs on both sides")))
    keys: set = set()
    for h in set(O.order) | set(T.order):
        sb, so, st = B.sections.get(h), O.sections.get(h), T.sections.get(h)
        if so is not None and st is not None:
            keys.add(h)
            continue
        side = so if so is not None else st
        if sb is None:
            keys.add(h)              # added on one side: kept
        elif (side.lead, side.entries, side.tail) != (sb.lead, sb.entries, sb.tail):
            where = ("deleted here and changed on" if so is None
                     else "changed here and deleted on")
            raise Refusal(f"the section '{h}' is {where} {theirs}")
    for h in weave(keys, B.order, O.order, T.order):
        sb, so, st = B.sections.get(h), O.sections.get(h), T.sections.get(h)
        if so is None or st is None:
            s = so or st
            out += [h] + s.lead + s.entries + s.tail
        else:
            out += _merge_section(h, sb, so, st, rx, theirs)
    return _join(out, eol, (O if o else T).open_end)


# -------------------------------------------------------------------- CLI

def _rel(field: str, base_dir: str, n: int, what: str) -> str:
    if (not field or os.path.isabs(field) or field[:1] in ("/", "\\")
            or os.path.splitdrive(field)[0]):
        raise UsageError(
            f"manifest line {n}: {what} '{field}' is not a path relative to the manifest"
        )
    return os.path.join(base_dir, field)


def _read_manifest(manifest: str) -> list[dict]:
    raw = Path(manifest).read_bytes().decode("utf-8")
    base_dir = os.path.dirname(os.path.abspath(manifest))
    entries: list[dict] = []
    seen: set = set()
    lines = raw.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    for n, line in enumerate(lines, start=1):
        fields = line.split("\t")
        if len(fields) != 6 or "\r" in line:
            raise UsageError(f"manifest line {n}: want 6 TAB-separated fields, LF-terminated")
        kind, path, *sides, out = fields
        if kind not in KINDS:
            raise UsageError(f"manifest line {n}: unknown kind '{kind}'")
        if not path or (kind, path) in seen:
            raise UsageError(f"manifest line {n}: repo path '{path}' empty or repeated")
        seen.add((kind, path))
        if out == ABSENT and kind != "wbs-context":
            raise UsageError(f"manifest line {n}: out is '{ABSENT}'; every line names one")
        names = ("base", "ours", "theirs")
        files = [None if s == ABSENT else _rel(s, base_dir, n, name)
                 for s, name in zip(sides, names)]
        # A wbs-context out of '-': the WBS.md is absent in git's merged tree.
        entries.append({"n": n, "kind": kind, "path": path, "sides": files,
                        "out": None if out == ABSENT else _rel(out, base_dir, n, "out")})
    entries.sort(key=lambda e: (KINDS.index(e["kind"]), e["n"]))
    return entries


def _read_bytes(file: str | None) -> bytes | None:
    return None if file is None else Path(file).read_bytes()


def _read(file: str | None) -> str | None:
    data = _read_bytes(file)
    return None if data is None else data.decode("utf-8")


def _merge_line(entry: dict, theirs: str, cite_re: str, context: dict) -> str | None:
    """One manifest line's merged text, or None for a line that is only read.
    `context` maps a directory to its WBS.md (base, ours, theirs, merged)."""
    kind, path = entry["kind"], entry["path"]
    folder = os.path.dirname(path)
    if kind == "wbs-context":
        b, o, t = (_read(f) for f in entry["sides"])
        context[folder] = (b, o, t, _read(entry["out"]))
        return None
    # Bytes for ownership: a side that is not UTF-8 is an unreadable record
    # (a refusal).
    read = _read_bytes if kind == "ownership" else _read
    b, o, t = (read(f) for f in entry["sides"])
    if o is None and t is None:
        raise UsageError(
            f"manifest line {entry['n']}: {path} is absent on both sides: "
            "git's result stands, so the path is not merged"
        )
    if kind == "ownership":
        if folder not in context:
            raise UsageError(
                f"manifest line {entry['n']}: {path} has no wbs or wbs-context line "
                "for its directory"
            )
        wb, wo, wt, wm = context[folder]
        return merge_ownership(path, b, o, t, wb, wo, wt, wm, theirs)
    if kind == "wbs":
        merged = merge_wbs(b, o, t, theirs)
        context[folder] = (b, o, t, merged)
        return merged
    return merge_potholes(b, o, t, cite_re, theirs)


def same_text(kind: str, path: str, git: bytes, merged: bytes) -> bool:
    """Whether git's merged text of a path git merged cleanly stands against
    the entry merge's: read by this module's own readers, git's holds no issue
    on two rows (nothing a reader refuses) and the same rows with the same
    values and parents (a WBS.md), the same entries (an ownership file), or the
    same preamble and sections, each with the same lead and tail lines and the
    same entries (a register). Order is not compared."""
    try:
        if kind == "ownership":
            return _read_record(git, path, "x") == _read_record(merged, path, "x")
        a, b = git.decode("utf-8"), merged.decode("utf-8")
        if kind == "wbs":
            def rows(doc: Doc) -> dict:
                return {k: (r.glyph, r.text, r.meta, r.parent) for k, r in doc.by_key.items()}
            return rows(Doc(a, "x")) == rows(Doc(b, "x"))

        def sections(reg: Register) -> tuple:
            return (reg.preamble, {h: (s.lead, set(s.entries), s.tail)
                                   for h, s in reg.sections.items()})
        return sections(Register(a, "x")) == sections(Register(b, "x"))
    except Refusal:
        return False


def _run_same(listing: str) -> int:
    raw = Path(listing).read_bytes().decode("utf-8")
    base_dir = os.path.dirname(os.path.abspath(listing))
    stands: list[str] = []
    lines = raw.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    for n, line in enumerate(lines, start=1):
        fields = line.split("\t")
        if len(fields) != 4 or "\r" in line or fields[0] not in ("wbs", "ownership", "potholes"):
            raise UsageError(f"--same line {n}: want <kind> <path> <git> <merged>, LF-terminated")
        kind, path, git, merged = fields
        a = _read_bytes(_rel(git, base_dir, n, "git"))
        b = _read_bytes(_rel(merged, base_dir, n, "merged"))
        if same_text(kind, path, a, b):
            stands.append(path)
    sys.stdout.buffer.write("".join(f"{p}\n" for p in stands).encode("utf-8"))
    return 0


def _run(argv: list[str]) -> int:
    if len(argv) == 2 and argv[0] == "--same":
        return _run_same(argv[1])
    if len(argv) != 3 or not argv[0]:
        raise UsageError(USAGE)
    manifest, theirs, cite_re = argv
    entries = _read_manifest(manifest)
    context: dict = {}
    outputs: list[tuple[str, str]] = []
    for entry in entries:
        try:
            merged = _merge_line(entry, theirs, cite_re, context)
        except Refusal as r:
            detail = " ".join(r.detail.split())
            sys.stdout.buffer.write(f"{entry['path']}: {detail}\n".encode("utf-8"))
            sys.stdout.buffer.flush()
            return 1
        if merged is not None:
            outputs.append((entry["out"], merged))
    for out, text in outputs:
        Path(out).write_bytes(text.encode("utf-8"))
    return 0


def main(argv: list[str]) -> int:
    try:
        return _run(argv)
    except UsageError as e:
        print(f"devdoc-merge: {e}", file=sys.stderr)
    except BaseException as e:  # every failure is exit 2: exit 1 is a refusal only
        print(f"devdoc-merge: internal error: {type(e).__name__}: {e}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
