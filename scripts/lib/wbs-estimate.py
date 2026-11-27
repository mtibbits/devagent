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

RECORD_NAME = "WBS-ownership.jsonl"
HEADER_LINE = '{"devagent_wbs_ownership": 1}'
SOURCES = ("confirmed", "derived", "edited")
RECORDED_SOURCES = wbs_parser.PROVENANCE_VALUES


def record_path(wbs_path) -> str:
    """The record beside WBS.md, by the lexical dirname of the path as given:
    a symlinked WBS.md keeps its record beside the link."""
    return os.path.join(os.path.dirname(str(wbs_path)), RECORD_NAME)


def _identity_sort_key(item):
    (kind, ident), key = item
    return (0 if kind == "issue" else 1, ident if kind == "issue" else tuple(ident), key)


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
        for (identity, key), (value, src) in sorted(self.entries.items(), key=_identity_sort_key):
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
