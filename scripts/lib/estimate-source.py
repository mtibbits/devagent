#!/usr/bin/env python3
"""One issue's estimate, from the first source that carries it (#937; spec §13.7).

`read_source(issue_dir, devdoc, issue, key)` reads `est` (agent time) or `tok`
(tokens) and walks three sources in order, stopping at the first that has the
key:
  1. plan: the deciding `Estimate (scope|confirmed)` line of
     `<issue_dir>/imPlan.md` (plan-estimate.py's `read_file`). No file, no
     line, or a line without the key falls through. An unreadable line or file
     (class `unreadable`) and a block problem on the deciding line (class
     `block-problem`) stop the walk.
  2. wbs: the issue's leaf in `<devdoc>/WBS.md` (identity `("issue", <issue>)`,
     wbs-estimate.py's `index_leaves`). No file, no leaf or no key falls
     through; a file that cannot be read or parsed, or leaves that disagree,
     stop the walk (class `unreadable`).
  3. estimates (`est` only, and only for an `Issue-<digits>` id): the newest
     `<devdoc>/estimates-<YYYY-MM-DD>-*.md` dated ESTIMATES_SCALE_FROM or later
     with a row for the issue, in a pipe table whose header's first cell is `#`
     and which has an `hours` column. The first such row in a file decides; an
     empty cell falls through to the next file. A bare number or range is hours.
     A file that cannot be read or is not UTF-8 stops the walk (`unreadable`).
Every value goes through wbs-parser.py's `classify_estimate` (#737). A class
other than `time` (est) or `tokens` (tok) is `unevaluated` with that class and
source; nothing anywhere is `unevaluated`, source null, class `absent` (or
`unsupported-id` when only the estimates file could have answered and the id
has no number). An unevaluated answer never carries a number: never zero.

Result keys: schema (1), key, status (`value` | `unevaluated`), source
(`plan` | `wbs` | `estimates` | null), path, line, class, raw, low, high, mid
(the midpoint, an int when integral). est bounds are agent hours, tok bounds
token counts.
CLI: `estimate-source.py --issue-dir <d> [--quarantined] <est|tok>` (issue =
the dir's name, devdoc = its parent; scripts/estimate-source.sh resolves
`--project` and the quarantine marker): one JSON line; exit 0 value, 1
unevaluated, 2 usage, 4 internal. Stdlib only, Python 3.8.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import re
import sys
from pathlib import Path

SCHEMA = 1
KEYS = ("est", "tok")
MEASURED = {"est": "time", "tok": "tokens"}
# The first estimates file on the measured scale (devDoc estimates-2026-11-09-calibrated.md).
ESTIMATES_SCALE_FROM = "2026-11-09"
ESTIMATES_NAME_RE = re.compile(r"estimates-([0-9]{4}-[0-9]{2}-[0-9]{2})-[^/]*\.md")
ISSUE_NUMBER_RE = re.compile(r"Issue-([0-9]+)")
BARE_HOURS_RE = re.compile(r"[0-9]+(?:\.[0-9]+)?(?:-[0-9]+(?:\.[0-9]+)?)?")


def _load(name: str, filename: str):
    path = Path(__file__).resolve().parent / filename
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


try:
    plan_estimate = _load("_estimate_source_plan_estimate", "plan-estimate.py")
    wbs_parser = _load("_estimate_source_wbs_parser", "wbs-parser.py")
    wbs_estimate = _load("_estimate_source_wbs_estimate", "wbs-estimate.py")
    _LOAD_ERROR: BaseException | None = None
except BaseException as exc:  # reported as exit 4 by main(); a library import raises
    if __name__ != "__main__":
        raise
    plan_estimate = wbs_parser = wbs_estimate = None
    _LOAD_ERROR = exc


def _result(key, status, source=None, path=None, line=None, cls="absent", raw=None,
            low=None, high=None) -> dict:
    mid = wbs_parser.est_num(plan_estimate.mid(low, high)) if status == "value" else None
    return {"schema": SCHEMA, "key": key, "status": status, "source": source,
            "path": None if path is None else str(path), "line": line, "class": cls,
            "raw": raw, "low": low, "high": high, "mid": mid}


def _answer(key, c: dict, source, path, line) -> dict:
    """A classified value: `value` when measured, else unevaluated with its class."""
    if c["class"] == MEASURED[key]:
        return _result(key, "value", source, path, line, c["class"], c["raw"],
                       c["low"], c["high"])
    return _result(key, "unevaluated", source, path, line, c["class"], c["raw"])


def _classify(key, value) -> dict:
    return wbs_parser.classify_estimate(key, value.strip() if isinstance(value, str) else value)


def _from_plan(issue_dir, key):
    path = Path(issue_dir) / "imPlan.md"
    if not os.path.lexists(path):
        return None
    try:
        r = plan_estimate.read_file(path)
    except OSError:
        return _result(key, "unevaluated", "plan", path, None, "unreadable")
    if r["status"] == "absent":
        return None
    if r["status"] == "unreadable":
        return _result(key, "unevaluated", "plan", path, r["line"], "unreadable")
    if any(p["line"] == r["line"] for p in r["problems"]):
        return _result(key, "unevaluated", "plan", path, r["line"], "block-problem")
    c = r[key]
    if c["class"] == "absent":
        return None
    return _answer(key, c, "plan", path, r["line"])


def _from_wbs(devdoc, issue, key):
    path = Path(devdoc) / "WBS.md"
    if not os.path.lexists(path):
        return None
    try:
        tree = wbs_parser.parse_file(path)
        nodes = wbs_estimate.index_leaves(tree).get(("issue", issue), [])
    except (OSError, ValueError, RecursionError):
        return _result(key, "unevaluated", "wbs", path, None, "unreadable")
    carrying = [n for n in nodes if n.get("meta", {}).get(key) is not None]
    if not carrying:
        return None
    values = {json.dumps(n["meta"][key], sort_keys=True) for n in carrying}
    line = carrying[0].get("source_line")
    if len(values) > 1:
        return _result(key, "unevaluated", "wbs", path, line, "unreadable")
    return _answer(key, _classify(key, carrying[0]["meta"][key]), "wbs", path, line)


def _cells(line: str) -> list:
    inner = line.strip()
    inner = inner[1:] if inner.startswith("|") else inner
    inner = inner[:-1] if inner.endswith("|") else inner
    return [c.strip() for c in inner.split("|")]


def _row_in(text: str, number: str):
    """(line number, hours cell) of the first row for `#<number>` in a
    qualifying table, or None."""
    hours_at = None
    in_table = False
    for lineno, line in enumerate(text.split("\n"), 1):
        line = line[:-1] if line.endswith("\r") else line
        if not line.lstrip().startswith("|"):
            in_table, hours_at = False, None
            continue
        cells = _cells(line)
        if not in_table:
            in_table = True
            lowered = [c.lower() for c in cells]
            if cells and cells[0] == "#" and "hours" in lowered:
                hours_at = lowered.index("hours")
            continue
        if hours_at is None:
            continue
        if cells and cells[0] == f"#{number}":
            return lineno, (cells[hours_at] if hours_at < len(cells) else "")
    return None


def _from_estimates(devdoc, issue, key):
    m = ISSUE_NUMBER_RE.fullmatch(issue)
    if m is None:
        return _result(key, "unevaluated", cls="unsupported-id")
    number = str(int(m.group(1)))
    found = []
    for name in os.listdir(devdoc):
        n = ESTIMATES_NAME_RE.fullmatch(name)
        if n and n.group(1) >= ESTIMATES_SCALE_FROM:
            found.append((n.group(1), name))
    for _date, name in sorted(found, reverse=True):
        path = Path(devdoc) / name
        try:
            with open(path, encoding="utf-8", newline="") as fh:
                text = fh.read()
        except (OSError, UnicodeDecodeError):
            # Stop, never fall through to an older file: its figure would read
            # as this source's value (spec §13.7).
            return _result(key, "unevaluated", "estimates", path, None, "unreadable")
        row = _row_in(text, number)
        if row is None or not row[1]:
            continue
        lineno, cell = row
        value = cell + "h" if BARE_HOURS_RE.fullmatch(cell) else cell
        return _answer(key, _classify(key, value), "estimates", path, lineno)
    return None


def read_source(issue_dir, devdoc, issue: str, key: str) -> dict:
    """The issue's `key` estimate from the first source carrying it."""
    if key not in KEYS:
        raise ValueError(f"estimate-source: key '{key}' is not est or tok")
    sources = [lambda: _from_plan(issue_dir, key), lambda: _from_wbs(devdoc, issue, key)]
    if key == "est":
        sources.append(lambda: _from_estimates(devdoc, issue, key))
    for source in sources:
        found = source()
        if found is not None:
            return found
    return _result(key, "unevaluated")


def quarantined(key: str) -> dict:
    """The answer for a quarantined issue dir: no source is read."""
    return _result(key, "unevaluated", cls="quarantined")


def _parse_args(argv):
    ap = argparse.ArgumentParser(prog="estimate-source",
                                 description="Read one issue's est or tok estimate.")
    ap.add_argument("--issue-dir", required=True, help="the issue's devdoc directory")
    ap.add_argument("--quarantined", action="store_true",
                    help="answer quarantined without reading any source")
    ap.add_argument("key", help="est or tok")
    args = ap.parse_args(argv)
    if args.key not in KEYS:
        ap.error(f"key '{args.key}' is not est or tok")
    if not os.path.isdir(args.issue_dir):
        ap.error(f"no such issue dir: {args.issue_dir}")
    return args


def main(argv=None) -> int:
    try:
        if _LOAD_ERROR is not None:
            raise _LOAD_ERROR
        args = _parse_args(argv)
        issue_dir = Path(args.issue_dir).resolve()
        if args.quarantined:
            r = quarantined(args.key)
        else:
            r = read_source(issue_dir, issue_dir.parent, issue_dir.name, args.key)
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")
        sys.stdout.write(json.dumps(r, ensure_ascii=False) + "\n")
        sys.stdout.flush()
        return 0 if r["status"] == "value" else 1
    except SystemExit:
        raise
    except BaseException as e:  # never let a crash read as an answer
        sys.stderr.write(f"estimate-source: internal error: {type(e).__name__}: {e}\n")
        return 4


if __name__ == "__main__":
    sys.exit(main())
