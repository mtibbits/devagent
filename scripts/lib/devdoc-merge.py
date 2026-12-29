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
    2  usage, a case not merged yet, or any internal error, on stderr. The CLI
       catches every exception, so exit 1 is always a well-formed refusal.

I/O is bytes decoded as UTF-8; nothing is written in text mode.

WBS rows (Task 1 of #1365). Rows are read with wbs-parser.py's own parse_text
(loaded with importlib from this directory, as wbs-estimate.py does; there is
no second parser here). An entry is `("issue", id)` for a row with `issue:`,
else `("row", parent key, text, n)`, n counting same-text issue-less siblings
under that parent from 1. One issue on two rows on any side refuses. Each
row's values merge three-way in groups (GROUPS, then every other meta key on
its own): a value only one side changed is taken; both changed differently
(a row absent from the base counts as added on both) follows the group's rule
(_RULES) or refuses. A merged row comes from the side whose line already holds
the merged values, verbatim; else from the body side's line, re-rendered as a
one-line document by wbs-parser.py's render_document (U2). Every output line
takes the sides' dominant line ending; sides that disagree refuse. The merged
text must add no parser warning neither side had (new_warnings).

Extension points: placement (Task 2) replaces _layout, which today merges only
when both sides kept one row structure and one set of non-row lines, and
exits 2 otherwise (NotMerged), so nothing a later rule would keep is dropped.
Ownership (Task 3) and potholes (Task 4) are dispatched from _merge_line; they
exit 2 until their task lands.
"""

from __future__ import annotations

import contextlib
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
USAGE = "usage: devdoc-merge.py <manifest> <theirs-name> <cite-re>"


class Refusal(Exception):
    """A merge no rule covers: the CLI prints `<repo path>: <detail>`, exit 1."""

    def __init__(self, detail: str):
        super().__init__(detail)
        self.detail = detail


class NotMerged(Exception):
    """A case this merger does not handle yet: exit 2, never a guess."""


class UsageError(Exception):
    """A bad command line or manifest: exit 2."""


# ---------------------------------------------------------------- WBS reading

class Row:
    """One node line of a WBS.md side."""

    __slots__ = ("key", "glyph", "text", "meta", "parent", "depth", "index",
                 "body", "trailer")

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

    def values(self) -> tuple:
        return (self.glyph, self.text, self.meta)


class Doc:
    """One side of a WBS.md: its rows in line order, and the lines around them."""

    def __init__(self, text: str, where: str):
        self.where = where
        self.text = text
        self.tree = _parse(text)
        lines = text.splitlines(keepends=True)
        bodies = [wbs_parser._body(line) for line in lines]
        terms, _ = wbs_parser._line_ends(lines, bodies)
        self.eol = _dominant(terms)
        self.open_end = bool(lines) and not terms[-1]
        self.rows: list[Row] = []
        self.by_key: dict = {}
        self._walk(self.tree, None, Counter())
        self.rows.sort(key=lambda r: r.index)
        starts = [r.index for r in self.rows] + [len(lines)]
        self.preamble = bodies[: starts[0]]
        for row, nxt in zip(self.rows, starts[1:]):
            row.body = bodies[row.index]
            row.trailer = bodies[row.index + 1 : nxt]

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
            self._walk(node, key, seen)


def _parse(text: str) -> dict:
    # parse_text reports an unclosed fence on stderr; the CLI's stderr is for
    # its own errors, and the merged text is checked by new_warnings instead.
    with contextlib.redirect_stderr(io.StringIO()):
        return wbs_parser.parse_text(text)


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
    return Doc(text or "", where)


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


def merge_row(key, rb: Row | None, ro: Row, rt: Row, theirs: str) -> dict:
    """The merged values of one entry on both sides: {field: value}, with
    `glyph`, `text` and every meta key (None for absent). Raises Refusal."""
    extra: list[str] = []
    for row in (ro, rt, rb):
        if row is not None:
            extra += [k for k in row.meta if k not in _GROUPED and k not in extra]
    merged: dict = {}
    for name, fields in GROUPS + tuple((k, (k,)) for k in extra):
        vb = _NO_ROW if rb is None else tuple(_get(rb, f) for f in fields)
        vo = tuple(_get(ro, f) for f in fields)
        vt = tuple(_get(rt, f) for f in fields)
        if vo == vt:
            value = vo
        elif vb == vo:
            value = vt
        elif vb == vt:
            value = vo
        else:
            rule = _RULES.get(name)
            if rule is None:
                raise _contested(key, fields, vb, vo, vt, theirs)
            value = rule(key, fields, vb, vo, vt, theirs)
        merged.update(zip(fields, value))
    return merged


def _merged_meta(merged: dict, body: Row, other: Row) -> dict:
    """The merged meta in the body side's key order, then the other side's."""
    meta: dict = {}
    for row in (body, other):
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


# ------------------------------------------------------------------ layout

def _shape(doc: Doc) -> tuple:
    return (tuple(doc.preamble),
            tuple((r.key, r.parent, r.depth, tuple(r.trailer)) for r in doc.rows))


def _layout(B: Doc, O: Doc, T: Doc, theirs: str):
    """Where each merged row goes: (preamble, [(key, body side's Row)]), each
    row followed by its body side's trailer.

    Task 1 merges rows that stay in place: both sides must hold the same rows
    under the same parents, in the same order and at the same depth, with the
    same lines between them. Anything else is NotMerged (exit 2), so no row or
    line either side kept is dropped. Task 2 replaces this with the placement
    rules (trailers, parents, sibling weave, additions and deletions)."""
    if _shape(O) != _shape(T):
        raise NotMerged(
            "rows were added, removed or moved, or the lines between rows "
            "changed: placement is not merged yet (#1365 Task 2)"
        )
    return O.preamble, [(row.key, row) for row in O.rows]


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


def _row_body(merged: dict, body: Row, other: Row) -> str:
    meta = _merged_meta(merged, body, other)
    values = (merged["glyph"], merged["text"], meta)
    for row in (body, other):
        if row.values() == values:
            return row.body  # verbatim: that side's line already holds it
    return wbs_parser._body(render_row(body.body + "\n", *values))


def _eol_name(eol: str) -> str:
    return {"\r\n": "CRLF", "\n": "LF", "\r": "CR"}[eol]


# ------------------------------------------------------------------- WBS

def _warnings(text: str) -> list[str]:
    tree = _parse(text)
    found = wbs_parser.collect_parse_warnings(tree) + list(tree["exclusion_warnings"])
    return [re.sub(r"^line [0-9]+: ", "", w) for w in found]


def new_warnings(merged: str, o: str | None, t: str | None) -> list[str]:
    """Every parse warning (collect_parse_warnings plus exclusion_warnings,
    line prefixes stripped) of `merged` that neither side has, once each, in
    line order."""
    seen = set(_warnings(o or "")) | set(_warnings(t or ""))
    return list(dict.fromkeys(w for w in _warnings(merged) if w not in seen))


def merge_wbs(path: str, b: str | None, o: str | None, t: str | None,
              theirs: str) -> str:
    """The merged WBS.md text of one path (None: absent side). Raises Refusal,
    or NotMerged for a structure change Task 1 does not place."""
    O = read_wbs(o, "here")
    T = read_wbs(t, f"on {theirs}")
    B = read_wbs(b, "in the merge base")
    if O.eol and T.eol and O.eol != T.eol:
        raise Refusal(
            f"line endings differ: {_eol_name(O.eol)} here, {_eol_name(T.eol)} on {theirs}"
        )
    eol = O.eol or T.eol or B.eol or "\n"
    _check_same_text(B, O, T, theirs)
    merged = {
        key: merge_row(key, B.by_key.get(key), O.by_key[key], T.by_key[key], theirs)
        for key in O.by_key if key in T.by_key
    }
    preamble, placed = _layout(B, O, T, theirs)
    out: list[str] = list(preamble)
    for key, body in placed:
        other = (T if body is O.by_key.get(key) else O).by_key[key]
        out.append(_row_body(merged[key], body, other))
        out.extend(body.trailer)
    text = "".join(line + eol for line in out)
    if out and O.open_end:
        text = text[: -len(eol)]
    added = new_warnings(text, o, t)
    if added:
        raise Refusal(f"the merged file would add the parser warning: {added[0]}")
    return text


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
        if out == ABSENT:
            raise UsageError(f"manifest line {n}: out is '{ABSENT}'; every line names one")
        names = ("base", "ours", "theirs")
        files = [None if s == ABSENT else _rel(s, base_dir, n, name)
                 for s, name in zip(sides, names)]
        entries.append({"n": n, "kind": kind, "path": path, "sides": files,
                        "out": _rel(out, base_dir, n, "out")})
    entries.sort(key=lambda e: (KINDS.index(e["kind"]), e["n"]))
    return entries


def _read(file: str | None) -> str | None:
    return None if file is None else Path(file).read_bytes().decode("utf-8")


def _merge_line(entry: dict, theirs: str, cite_re: str, context: dict) -> str | None:
    """One manifest line's merged text, or None for a line that is only read.
    `context` maps a directory to its WBS.md (base, ours, theirs, merged)."""
    kind, path = entry["kind"], entry["path"]
    b, o, t = (_read(f) for f in entry["sides"])
    folder = os.path.dirname(path)
    if kind == "wbs":
        merged = merge_wbs(path, b, o, t, theirs)
        context[folder] = (b, o, t, merged)
        return merged
    if kind == "wbs-context":
        context[folder] = (b, o, t, _read(entry["out"]))
        return None
    raise NotMerged(f"{path}: {kind} entries are not merged yet (#1365)")


def _run(argv: list[str]) -> int:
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
    except (UsageError, NotMerged) as e:
        print(f"devdoc-merge: {e}", file=sys.stderr)
    except BaseException as e:  # every failure is exit 2: exit 1 is a refusal only
        print(f"devdoc-merge: internal error: {type(e).__name__}: {e}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
