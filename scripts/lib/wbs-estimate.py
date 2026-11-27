#!/usr/bin/env python3
"""The one write path for WBS.md's estimate keys (#754; spec §13.8).

`est` and `tok` each have a provenance key, `est_src` and `tok_src`
(`wbs-parser.py`'s PROVENANCE_KEYS). Devagent writes `confirmed` or `derived`
there, and an entry in the ownership record `WBS-ownership.jsonl` beside
WBS.md, when it writes a value; it replaces only a value it wrote and nobody
has touched since. Everything else is operator-owned.

The ownership record: UTF-8, LF, final newline. Line 1 is the header
`{"devagent_wbs_ownership": 1}`; each later line is one entry
`{"issue"|"path": …, "key": "est"|"tok", "value": …, "src": "confirmed"|"derived"}`,
sorted (issue entries by issue and key, then path entries by path and key).
A missing file reads as empty (`absent`). Any other read problem makes the
record `unreadable`, and an unreadable record is never written: no estimate
key is reconciled or written while it stays so.
"""
from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path


def _load_parser():
    path = Path(__file__).resolve().parent / "wbs-parser.py"
    spec = importlib.util.spec_from_file_location("_wbs_estimate_wbs_parser", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


wbs_parser = _load_parser()


def _load_tracker():
    path = Path(__file__).resolve().parent / "wbs-tracker.py"
    spec = importlib.util.spec_from_file_location("_wbs_estimate_wbs_tracker", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


trk = _load_tracker()
PLUGIN_ROOT = str(Path(__file__).resolve().parent.parent.parent)

RECORD_NAME = "WBS-ownership.jsonl"
HEADER_LINE = '{"devagent_wbs_ownership": 1}'
SOURCES = ("confirmed", "derived", "edited")
RECORDED_SOURCES = wbs_parser.PROVENANCE_VALUES


def record_path(wbs_path) -> str:
    """The record beside WBS.md, by the lexical dirname of the path as given:
    a symlinked WBS.md keeps its record beside the link."""
    return os.path.join(os.path.dirname(str(wbs_path)), RECORD_NAME)


def _entry_sort_key(k):
    """Sort key of an entry key `(identity, key)`: issue entries by (issue,
    key), then path entries by (path, key)."""
    (kind, ident), key = k
    return (0, (ident,), key) if kind == "issue" else (1, tuple(ident), key)


class Record:
    """The ownership record: `entries` maps `(identity, key)` to
    `(value, src)`; an identity is `("issue", id)` or `("path", (text, …))`."""

    def __init__(self, path, status: str, why: str | None = None, entries=None):
        self.path = str(path)
        self.status = status
        self.why = why
        self.entries: dict = dict(entries or {})
        self.dirty = False

    def get(self, identity, key):
        return self.entries.get((identity, key))

    def set(self, identity, key, value, src) -> None:
        if self.entries.get((identity, key)) != (value, src):
            self.entries[(identity, key)] = (value, src)
            self.dirty = True

    def drop(self, identity, key) -> None:
        if (identity, key) in self.entries:
            del self.entries[(identity, key)]
            self.dirty = True

    def text(self) -> str:
        lines = [HEADER_LINE]
        for (identity, key), (value, src) in sorted(self.entries.items(), key=lambda kv: _entry_sort_key(kv[0])):
            kind, ident = identity
            obj = {kind: ident if kind == "issue" else list(ident),
                   "key": key, "value": value, "src": src}
            lines.append(json.dumps(obj, ensure_ascii=False))
        return "\n".join(lines) + "\n"

    def save(self) -> None:
        """Write through `write_document` when dirty; never an unreadable record."""
        if self.status == "unreadable":
            raise RuntimeError(f"ownership record {self.path} is unreadable ({self.why}); not written")
        if not self.dirty:
            return
        wbs_parser.write_document(self.path, self.text())
        self.status = "ok"
        self.dirty = False


def _no_dup_keys(pairs):
    out = {}
    for k, v in pairs:
        if k in out:
            raise ValueError(f"duplicate key '{k}'")
        out[k] = v
    return out


def _nonempty_str(v) -> bool:
    return isinstance(v, str) and v != ""


def _entry(obj, lineno: int):
    """`((identity, key), (value, src))` of one entry line, or raise ValueError."""
    if not isinstance(obj, dict):
        raise ValueError(f"line {lineno} is not a JSON object")
    keys = set(obj)
    if keys == {"issue", "key", "value", "src"}:
        if not _nonempty_str(obj["issue"]):
            raise ValueError(f"line {lineno}: issue is not a non-empty string")
        identity = ("issue", obj["issue"])
    elif keys == {"path", "key", "value", "src"}:
        p = obj["path"]
        if not (isinstance(p, list) and p and all(_nonempty_str(x) for x in p)):
            raise ValueError(f"line {lineno}: path is not a non-empty list of non-empty strings")
        identity = ("path", tuple(p))
    else:
        raise ValueError(f"line {lineno}: keys are not issue or path, key, value, src")
    if obj["key"] not in wbs_parser.ESTIMATE_KEYS:
        raise ValueError(f"line {lineno}: key is not est or tok")
    if not _nonempty_str(obj["value"]):
        raise ValueError(f"line {lineno}: value is not a non-empty string")
    if obj["src"] not in RECORDED_SOURCES:
        raise ValueError(f"line {lineno}: src is not confirmed or derived")
    return (identity, obj["key"]), (obj["value"], obj["src"])


def _parse(data: bytes) -> dict:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as e:
        raise ValueError(f"not UTF-8 at byte {e.start}") from None
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    lines = [ln[:-1] if ln.endswith("\r") else ln for ln in lines]
    if not lines or lines[0] != HEADER_LINE:
        raise ValueError(f"line 1 is not the header {HEADER_LINE}")
    entries: dict = {}
    for lineno, line in enumerate(lines[1:], start=2):
        if not line.strip():
            continue
        try:
            obj = json.loads(line, object_pairs_hook=_no_dup_keys)
        except RecursionError:
            raise ValueError(f"line {lineno} nests too deeply") from None
        except ValueError as e:
            raise ValueError(f"line {lineno} is not one JSON object ({e})") from None
        k, v = _entry(obj, lineno)
        if k in entries:
            raise ValueError(f"line {lineno}: a second entry for the same leaf and key")
        entries[k] = v
    return entries


def load_record(path) -> Record:
    """The record at `path`: `absent` (no file), `ok`, or `unreadable` with `why`."""
    def _read() -> bytes:
        with open(path, "rb") as f:
            return f.read()
    try:
        data = wbs_parser._retry_windows_share(_read) if os.name == "nt" else _read()
    except FileNotFoundError:
        return Record(path, "absent")
    except OSError as e:
        return Record(path, "unreadable", f"cannot read: {e.strerror or e}")
    try:
        entries = _parse(data)
    except ValueError as e:
        return Record(path, "unreadable", str(e))
    return Record(path, "ok", None, entries)


# --- leaf identity ------------------------------------------------------------

def leaf_identity(node: dict, ancestors) -> tuple | None:
    """`("issue", id)` for a node with an `issue` key (a group too), else
    `("path", (ancestor texts…, text))` for a childless node, else None."""
    issue = node.get("meta", {}).get("issue")
    if isinstance(issue, str) and issue:
        return ("issue", issue)
    if not node.get("children"):
        return ("path", tuple(a["text"] for a in ancestors) + (node["text"],))
    return None


def _walk(tree: dict):
    """(node, ancestors) for every node, in document order."""
    stack = [(c, ()) for c in reversed(tree.get("children", []))]
    while stack:
        node, anc = stack.pop()
        yield node, list(anc)
        stack.extend((c, anc + (node,)) for c in reversed(node.get("children", [])))


def index_leaves(tree: dict) -> dict:
    """identity -> [node, …] for every node that has one."""
    out: dict = {}
    for node, anc in _walk(tree):
        ident = leaf_identity(node, anc)
        if ident is not None:
            out.setdefault(ident, []).append(node)
    return out


# --- messages -----------------------------------------------------------------

ORPHAN_CAP = 20


def _label(identity) -> str:
    kind, ident = identity
    return ident if kind == "issue" else f"'{ident[-1]}'"


def _node_label(node: dict, identity) -> str:
    return _label(identity) if identity is not None else f"'{node['text']}'"


def _show(v) -> str:
    if isinstance(v, list):
        return "[" + ", ".join(str(x) for x in v) + "]"
    return str(v)


def unreadable_line(record: Record) -> str:
    """The one `record-unreadable` line, its remedy chosen by git tracking."""
    import subprocess
    devdoc = os.path.dirname(record.path) or "."
    name = os.path.basename(record.path)
    try:
        tracked = subprocess.run(
            ["git", "-C", devdoc, "ls-files", "--error-unmatch", "--", name],
            capture_output=True, timeout=30).returncode == 0
    except (OSError, subprocess.SubprocessError):
        tracked = False
    if tracked:
        remedy = f"restore it with: git -C {devdoc} checkout -- {name}"
    else:
        remedy = ("delete it; every devagent-written estimate key then reads as "
                  "operator-owned (orphan) until reset to ?w")
    return (f"ownership record {record.path} is unreadable ({record.why}): "
            f"no estimate key written or reconciled; {remedy}")


# --- reconcile ----------------------------------------------------------------

def _line_body(tree: dict, node: dict) -> tuple[int, str] | None:
    line = node.get("source_line")
    src = tree.get("source_text")
    if not isinstance(line, int) or src is None:
        return None
    lines = src.splitlines(keepends=True)
    if not 1 <= line <= len(lines):
        return None
    return line, wbs_parser._body(lines[line - 1])


def _removable(tree: dict, node: dict) -> tuple[bool, int | None]:
    """Whether node's current meta can be spliced onto its source line."""
    at = _line_body(tree, node)
    if at is None:
        return True, None
    line, body = at
    return wbs_parser.splice_node_line(body, node.get("meta", {})) is not None, line


def _rekey(tree: dict, record: Record, only: set | None) -> list[str]:
    by_path: dict = {}
    for node, anc in _walk(tree):
        by_path.setdefault(tuple(a["text"] for a in anc) + (node["text"],), []).append(node)
    out = []
    for (identity, key) in sorted(record.entries, key=_entry_sort_key):
        kind, ident = identity
        if kind != "path":
            continue
        nodes = by_path.get(ident, [])
        if len(nodes) != 1:
            continue
        node = nodes[0]
        if only is not None and id(node) not in only:
            continue
        issue = node.get("meta", {}).get("issue")
        if not (isinstance(issue, str) and issue):
            continue
        target = ("issue", issue)
        if record.get(target, key) is not None:
            continue
        value = record.get(identity, key)
        record.drop(identity, key)
        record.set(target, key, *value)
        out.append(f"{issue}: {key} record entry re-keyed from path '{' > '.join(ident)}'")
    return out


def reconcile(tree: dict, record: Record, *, nodes=None, prune: bool = False) -> list[str]:
    """Re-key, then rows 1-7 of the reconcile table, then (with `prune`) drop
    entries that match no single node. Changes a node's meta only by removing
    a provenance key; an unreadable record changes nothing (one line)."""
    if record.status == "unreadable":
        return [unreadable_line(record)]
    only = None if nodes is None else {id(n) for n in nodes}
    out = _rekey(tree, record, only)
    index = index_leaves(tree)
    orphans: list[str] = []
    for node, anc in _walk(tree):
        if only is not None and id(node) not in only:
            continue
        identity = leaf_identity(node, anc)
        unique = identity is not None and len(index.get(identity, [])) == 1
        meta = node.setdefault("meta", {})
        label = _node_label(node, identity)
        for key in wbs_parser.ESTIMATE_KEYS:
            pkey = wbs_parser.PROVENANCE_KEYS[key]
            entry = record.get(identity, key) if unique else None
            has_p = pkey in meta
            pv = meta.get(pkey)
            if entry is not None:
                value, src = entry
                if not has_p:
                    record.drop(identity, key)
                    out.append(f"{label}: {pkey} removed by hand; {key} '{_show(meta.get(key))}' "
                               "is operator-owned (record entry dropped)")
                elif pv != src:
                    record.drop(identity, key)
                    out.append(f"{label}: {pkey} changed to '{_show(pv)}' (recorded {src}); "
                               f"{key} is operator-owned (record entry dropped)")
                elif meta.get(key) != value:
                    saved = dict(meta)
                    del meta[pkey]
                    ok, line = _removable(tree, node)
                    if not ok:
                        meta.clear()
                        meta.update(saved)
                        out.append(f"{label}: {pkey} cannot be removed in place on line {line}; "
                                   "left as is (record entry kept)")
                        continue
                    record.drop(identity, key)
                    cur = meta.get(key)
                    found = "no value" if cur is None else f"'{_show(cur)}'"
                    out.append(f"{label}: {key} edited by hand (recorded '{value}', found {found}); "
                               f"{pkey} removed, value kept")
                continue
            if not has_p:
                continue
            prov, invalid = wbs_parser.estimate_provenance(meta, key)
            if not invalid:
                orphans.append(f"{label}: {pkey}: {prov} has no record entry; {key} is operator-owned "
                               f"(remove {pkey}, or reset {key} to ?w to hand it back)")
            else:
                out.append(f"{label}: {pkey}: '{_show(pv)}' is not confirmed or derived; "
                           f"{key} is operator-owned (nothing changed)")
    out.extend(orphans[:ORPHAN_CAP])
    if len(orphans) > ORPHAN_CAP:
        out.append(f"{len(orphans) - ORPHAN_CAP} more orphans not shown")
    if prune:
        for (identity, key) in sorted(record.entries, key=_entry_sort_key):
            if len(index.get(identity, [])) != 1:
                record.drop(identity, key)
                out.append(f"{_label(identity)}: {key} record entry dropped (no single node matches it)")
    return out


# --- write rules --------------------------------------------------------------

_WRITE_CLASS = {"est": "time", "tok": "tokens"}


def _check_values(values: dict, source: str) -> None:
    if source not in SOURCES:
        raise ValueError(f"source '{source}' is not one of {', '.join(SOURCES)}")
    if not values:
        raise ValueError("no estimate value to write")
    for key, v in values.items():
        if key not in wbs_parser.ESTIMATE_KEYS:
            raise ValueError(f"key '{key}' is not est or tok")
        c = wbs_parser.classify_estimate(key, v)
        if c["class"] != _WRITE_CLASS[key]:
            raise ValueError(f"{key} value '{_show(v)}' is not a {_WRITE_CLASS[key]} estimate")


def apply(node: dict, record: Record, identity, values: dict, source: str) -> list[str]:
    """Rules a-c for each key in `values` (after `reconcile`): fill an absent
    or placeholder key; replace a devagent-owned key with a confirmed value;
    else keep it. Raises ValueError for a bad value or source before any
    change, RuntimeError on an unreadable record."""
    _check_values(values, source)
    if record.status == "unreadable":
        raise RuntimeError(f"ownership record {record.path} is unreadable ({record.why})")
    meta = node.setdefault("meta", {})
    label = _label(identity)
    out = []
    for key in wbs_parser.ESTIMATE_KEYS:
        if key not in values:
            continue
        v = values[key]
        pkey = wbs_parser.PROVENANCE_KEYS[key]
        cur = meta.get(key)
        cls = wbs_parser.classify_estimate(key, cur)["class"]
        entry = record.get(identity, key)
        owned = entry is not None and meta.get(pkey) == entry[1] and cur == entry[0]
        if cls in ("absent", "placeholder"):
            meta[key] = v
            if source == "edited":
                meta.pop(pkey, None)
                record.drop(identity, key)
            else:
                meta[pkey] = source
                record.set(identity, key, v, source)
            out.append(f"{label}: {key} set to '{v}' ({source})")
        elif owned and source == "confirmed":
            if cur == v and meta.get(pkey) == "confirmed":
                continue
            meta[key] = v
            meta[pkey] = "confirmed"
            record.set(identity, key, v, "confirmed")
            out.append(f"{label}: {key} replaced '{_show(cur)}' with '{v}' (confirmed)")
        elif cur != v:
            if owned:
                why = "approvals fill only absent or placeholder keys"
            elif pkey not in meta:
                why = f"no {pkey}"
            elif wbs_parser.estimate_provenance(meta, key)[1]:
                why = f"{pkey} is not confirmed or derived"
            else:
                why = f"{pkey} has no record entry"
            out.append(f"{label}: {key} kept '{_show(cur)}' (operator-owned: {why}); "
                       f"not replaced by '{v}'")
    return out


# --- the write path -------------------------------------------------------------

class Result:
    """`write_estimates`' outcome: `rc` (0 done or nothing to do, 1 nothing
    written or a partial write), `lines` (unprefixed), `wrote`."""

    def __init__(self, rc: int, lines: list[str], wrote: bool = False):
        self.rc, self.lines, self.wrote = rc, lines, wrote

    def __repr__(self) -> str:
        return f"Result(rc={self.rc}, wrote={self.wrote}, lines={self.lines!r})"


def add_unassigned_leaf(tree: dict, issue: str, meta: dict, glyph: str,
                        status_src: str | None) -> dict:
    """A new leaf for `issue` under the top-level `Unassigned` node (created
    at the end when missing), as `wbs update`'s auto-add builds it. `meta`
    is used as given; `status_src` is appended when not None."""
    unassigned = next((n for n in tree["children"] if n["text"] == "Unassigned"), None)
    if unassigned is None:
        unassigned = {"text": "Unassigned", "state": "pending", "glyph": " ", "depth": 1,
                      "meta": {}, "meta_unknown_keys": [], "children": [], "source_line": 0}
        tree["children"].append(unassigned)
    if status_src is not None:
        meta["status_src"] = status_src
    node = {"text": issue, "state": wbs_parser.STATE_GLYPHS.get(glyph, "pending"),
            "glyph": glyph, "depth": unassigned.get("depth", 1) + 1, "meta": meta,
            "meta_unknown_keys": [], "children": [], "source_line": 0}
    unassigned["children"].append(node)
    return node


def _locate(tree: dict, target: dict, sources) -> tuple[list, list]:
    """The nodes the target names, each as (node, ancestors)."""
    hits = []
    if "issue" in target:
        want = target["issue"]
        look = lambda iid: trk.parse_leaf(sources, iid)  # noqa: E731
        for node, anc in _walk(tree):
            if trk.same_issue(sources, node.get("meta", {}).get("issue"), want, resolve=look):
                hits.append((node, anc))
    else:
        want = tuple(target["path"])
        for node, anc in _walk(tree):
            if tuple(a["text"] for a in anc) + (node["text"],) == want:
                hits.append((node, anc))
    return hits


def _one_line_check(line_index: int, spliced: str):
    """check(old, new): the same line count, every line but the target's
    byte-identical, and the target's body the pre-flight's splice."""
    def check(old: str, new: str) -> bool:
        a, b = old.splitlines(keepends=True), new.splitlines(keepends=True)
        if len(a) != len(b):
            return False
        for i, (x, y) in enumerate(zip(a, b)):
            if i != line_index:
                if x != y:
                    return False
                continue
            bx, by = wbs_parser._body(x), wbs_parser._body(y)
            if by != spliced or x[len(bx):] != y[len(by):]:
                return False
        return True
    return check


def write_estimates(wbs_path, target, values, source, *, sources=(), project=None,
                    devdoc_dir=None, add_missing=False) -> Result:
    """Write estimate values onto one WBS.md leaf by the reconcile and write
    rules (#754; spec §13.8), the one write path for `est` and `tok`.

    `target` is `{"issue": id}` (found by `same_issue` over `sources`, the
    config-built source table `wbs update` uses) or `{"path": [ancestor
    texts…, leaf text]}`; `values` holds `est`, `tok` or both, each a time or
    token estimate; `source` (no default) is `confirmed`, `derived` or
    `edited`. `add_missing` (step 7 only) adds a missing issue under
    `Unassigned`, unless a wbs-exclude line names it.

    The caller holds the devDoc lock (#749) around the call: this parses
    WBS.md and loads the record itself, writes WBS.md through
    `write_markdown` (one line changed, or whole lines inserted), then the
    record through `write_document`. Raises ValueError for a bad value or
    source; every other failure is `rc` 1 with a line.
    """
    _check_values(values, source)
    wbs_path = str(wbs_path)
    label = target["issue"] if "issue" in target else f"'{target['path'][-1]}'"
    try:
        tree = wbs_parser.parse_file(wbs_path, project=project)
    except (OSError, UnicodeDecodeError) as e:
        return Result(1, [f"cannot read {wbs_path}: {e}; no estimate key written"])
    record = load_record(record_path(wbs_path))
    if record.status == "unreadable":
        return Result(1, [unreadable_line(record)])
    hits = _locate(tree, target, list(sources))
    lines: list[str] = []
    added = False
    if len(hits) > 1:
        at = ", ".join(str(n.get("source_line")) for n, _a in hits)
        return Result(0, [f"{label}: {len(hits)} rows name this issue (lines {at}); "
                          "no estimate key written"])
    if hits and hits[0][0].get("children"):
        node = hits[0][0]
        return Result(0, [f"{label}: the issue's row (line {node.get('source_line')}) has children; "
                          "no estimate key written"])
    if not hits:
        if not (add_missing and "issue" in target):
            return Result(1, [f"{label}: no WBS.md row names this issue; no estimate key written"])
        issue = target["issue"]
        look = lambda iid: trk.parse_leaf(list(sources), iid)  # noqa: E731
        excluded_at = next((ln for ln, x in tree.get("exclusions", [])
                            if trk.same_issue(list(sources), x, issue, resolve=look)), None)
        if excluded_at is not None:
            return Result(0, [f"{issue} is listed in a wbs-exclude line (line {excluded_at}); not added"])
        local = trk.checklist_state(Path(devdoc_dir), issue) if devdoc_dir else None
        got = trk.resolve(" ", "none", local, None, mr_hold=False)
        glyph, status_src = got if got is not None else (" ", None)
        node = add_unassigned_leaf(tree, issue, {"issue": issue, "est": "?w"}, glyph, None)
        identity = ("issue", issue)
        lines += apply(node, record, identity, values, source)
        if status_src is not None:
            node["meta"]["status_src"] = status_src
        added = True
        check = wbs_parser.inserted_only
    else:
        node, anc = hits[0]
        identity = leaf_identity(node, anc)
        lines += reconcile(tree, record, nodes=[node])
        lines += apply(node, record, identity, values, source)
        at = _line_body(tree, node)
        line_no, body = at
        spliced = wbs_parser.splice_node_line(body, node["meta"])
        if spliced is None:
            return Result(1, lines + [f"{_label(identity)}: line {line_no} cannot be edited in place; "
                                      "nothing written"])
        check = _one_line_check(line_no - 1, spliced)
    try:
        wrote = wbs_parser.write_markdown(wbs_path, tree, check)
    except (ValueError, OSError) as e:
        return Result(1, lines + [f"cannot write {wbs_path}: {e}; nothing written"])
    try:
        record_dirty = record.dirty
        record.save()
    except Exception as e:  # noqa: BLE001 — any save failure is reported, never raised
        if not wrote:
            return Result(1, lines + [f"cannot write {record.path}: {e}; nothing written"])
        who = target["issue"] if "issue" in target else "<issue>"
        return Result(1, lines + [
            f"WBS.md was written but {record.path} was not ({e}); the keys just written have no "
            "record entry and are operator-owned; fix the cause, reset them to ?w, and re-run: "
            f"bash {PLUGIN_ROOT}/scripts/wbs-estimate.sh confirm {project or '<project>'} {who}"], True)
    return Result(0, lines, wrote or record_dirty or added)
