#!/usr/bin/env python3
"""The plan's structured estimate, read back (#738; spec §13.7).

The scope step writes `- Estimate (scope): {est: …, tok: …}` under the plan's
`### Size estimate` heading, and the tighten step writes
`- Estimate (confirmed): {…}` directly below it. This module finds those
lines; it owns no value grammar of its own. The block is a WBS metadata block, read
by `wbs-parser.py`'s `_parse_meta_walk`, and each value is classified by its
`classify_estimate` (#737). Fenced lines are skipped by one linear pass over
`wbs-parser.py`'s `_FENCE_RE` (an opener with no closer runs to the end of the
file); the parser's own `_classify_lines` pairs fences in quadratic time on
unclosed openers, so it is not used here.

Reading rules: a heading whose text starts with `Size estimate` opens the
section and any other heading closes it. Inside it, a line that fullmatches
ESTIMATE_LINE_RE is an estimate line, and any other line that matches
ESTIMATE_NEAR_MISS_RE, or holds a `{` block with an `est` or `tok` key
(BRACED_ESTIMATE_RE: a drifted label), is a near-miss; the last of these decides (`present`,
or `unreadable` for a near-miss). With none, an estimate-shaped line anywhere
else outside a fence makes the result `unreadable`; so does one hidden by a
fence that never closes (a problem names the opener); with none at all it is
`absent`. `est` and `tok` come from the deciding line only. A confirmed line's
`changed` compares the classes and bounds of both values with the nearest
earlier scope line.

Line bins (#937): the scope line also carries four line counts, `prod`,
`tests`, `docs` and `other` (BIN_KEYS), each a bare `N` or `N-M`
(`classify_lines`); the reader passes them through in `meta` and its eleven
result keys are unchanged. `size_check(result)` is scope's gate: it passes only
a deciding line whose `est` is agent time and whose four bins are measured
(`tok` may be `?` or a token value), and prints their midpoints.

API: `read_estimate(text)`, `read_file(path)`, `impact_line(result)`,
`classify_lines(value)`, `mid(low, high)`, `mid_text(low, high)`,
`size_check(result)`.
CLI: `plan-estimate.sh [--json | --impact-line | --size-check] <imPlan.md>`,
exit 0 present, 1 absent, 3 unreadable (one stdout line each), 2 usage or
unreadable file, 4 internal error. `--size-check` prints `size: prod:<P>
tests:<T> docs:<D> other:<O> hours:<H>` (exit 0), `size absent: …` (1) or
`size incomplete: <reason>[; <reason>…]` (3). Stdlib only; reads nothing but
the one path it is given.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import re
import sys
from decimal import Context, Decimal
from pathlib import Path


def _load_parser():
    path = Path(__file__).resolve().parent / "wbs-parser.py"
    spec = importlib.util.spec_from_file_location("_plan_estimate_wbs_parser", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


try:
    wbs_parser = _load_parser()
    _LOAD_ERROR: BaseException | None = None
except BaseException as exc:  # reported as exit 4 by main(); a library import raises
    if __name__ != "__main__":
        raise
    wbs_parser = None
    _LOAD_ERROR = exc

SCHEMA = 1
SECTION_TITLE = "Size estimate"
EXIT_CODES = {"present": 0, "absent": 1, "unreadable": 3}
IMPACT_LABEL = "- Estimate vs actual (interim):"
INTERIM_NOTE = ("interim: actuals stop at the impact step and count only the "
                "transcripts cost-report read")

# A heading's marker; its text is the rest of the line less trailing ` \t#`.
HEADING_PREFIX_RE = re.compile(r" {0,3}#{1,6}[ \t]+")
ESTIMATE_LINE_RE = re.compile(
    r"[ \t]*[-*+][ \t]+\*{0,2}Estimate \((?P<kind>scope|confirmed)\)\*{0,2}:\*{0,2}"
    r"[ \t]*`?\{(?P<body>[^{}`]*)\}`?[ \t]*")
# Anything labelled like an estimate line: a bullet, a numbered item, a
# blockquote or bare text, any case. `.match`, so anchored at the line start.
ESTIMATE_NEAR_MISS_RE = re.compile(
    r"[ \t]*(?:>[ \t]*)*(?:(?:[-*+]|[0-9]{1,9}[.)])[ \t]+)?[*_`]{0,3}"
    r"Estimate[ \t]*\([ \t]*(?:scope|confirmed)\b", re.I)
# Inside a size section only: a `{…}` block with an est or tok key under any
# other label is an estimate written in the wrong form, never silently absent.
BRACED_ESTIMATE_RE = re.compile(r"\{[^{}]*\b(?:est|tok)[ \t]*:")

NEAR_MISS_MESSAGE = ("estimate-shaped line is not in the form "
                     "`- Estimate (scope|confirmed): {est: <time>, tok: <tokens>}`")
OUTSIDE_MESSAGE = "estimate-shaped line outside a `### Size estimate` section"
UNCLOSED_MESSAGE = "code fence opened here never closes; it hides an estimate-shaped line"
# `{key}` is est or tok; only est classifies as non-time.
REASONS = {"absent": "no {key} value", "placeholder": "{key} is a placeholder",
           "non-time": "{key} is not in h, d or w", "unparseable": "{key} is unparseable"}
MEASURED = {"est": "time", "tok": "tokens"}

# #937: the scope line's four line bins, each a bare line count or `N-M` range
# (no thousands comma: it would split the block). `[0-9]`, never `\d`.
BIN_KEYS = ("prod", "tests", "docs", "other")
LINES_VALUE_RE = re.compile(r"(?P<lo>[0-9]{1,7})(?:-(?P<hi>[0-9]{1,7}))?")
SIZE_ABSENT = "size absent: no structured estimate"
SIZE_INCOMPLETE = "size incomplete: "
# Midpoints are computed under this context, never the caller's.
_MID_CONTEXT = Context(prec=28)


def _lines(text: str) -> list[str]:
    return [x[:-1] if x.endswith("\r") else x for x in text.split("\n")]


def _fenced(lines: list[str]) -> tuple[list[bool], int | None]:
    """True for each fence or code line: one pass, an unclosed fence runs to EOF.

    Also returns the index of the opener left open at EOF, or None."""
    out = [False] * len(lines)
    run = None
    opener = None
    for i, line in enumerate(lines):
        m = wbs_parser._FENCE_RE.match(line)
        if run is None:
            if m and not (m.group("run")[0] == "`" and "`" in m.group("info")):
                run = m.group("run")
                opener = i
                out[i] = True
            continue
        out[i] = True
        if (m and m.group("run")[0] == run[0] and len(m.group("run")) >= len(run)
                and not m.group("info").strip()):
            run = None
    return out, (opener if run is not None else None)


def _classify(meta: dict, key: str):
    value = meta.get(key)
    if isinstance(value, str):
        value = value.strip()
    return wbs_parser.classify_estimate(key, value)


def _empty(status: str, problems: list) -> dict:
    return {"schema": SCHEMA, "status": status, "source": None, "changed": None,
            "line": None, "text": None, "est": None, "tok": None, "meta": None,
            "scope": None, "problems": problems}


def read_estimate(text: str) -> dict:
    """The issue's estimate from a plan's text (C1 reading rules)."""
    lines = _lines(text)
    fenced, unclosed = _fenced(lines)
    in_section = False
    entries: list[dict] = []  # in-section estimate lines and near-misses, in order
    outside = None  # the last estimate-shaped line outside a size section
    problems: list[dict] = []
    for idx, line in enumerate(lines):
        if fenced[idx]:
            continue
        lineno = idx + 1
        h = HEADING_PREFIX_RE.match(line)
        if h:
            in_section = line[h.end():].rstrip(" \t#").startswith(SECTION_TITLE)
            continue
        if in_section:
            m = ESTIMATE_LINE_RE.fullmatch(line)
            if m:
                meta, walk = wbs_parser._parse_meta_walk(m.group("body"))
                messages = [msg for _code, msg in walk]
                problems.extend({"line": lineno, "message": msg} for msg in messages)
                entries.append({"line": lineno, "text": line, "kind": m.group("kind"),
                                "meta": meta})
                continue
            if ESTIMATE_NEAR_MISS_RE.match(line) or BRACED_ESTIMATE_RE.search(line):
                problems.append({"line": lineno, "message": NEAR_MISS_MESSAGE})
                entries.append({"line": lineno, "text": line, "kind": None})
            continue
        if ESTIMATE_NEAR_MISS_RE.match(line):
            problems.append({"line": lineno, "message": OUTSIDE_MESSAGE})
            outside = {"line": lineno, "text": line, "kind": None}
    win = entries[-1] if entries else outside
    if win is None and unclosed is not None:
        # Never silent absent (A7): an unclosed fence hiding an estimate-shaped line.
        hidden = next((j for j in range(unclosed + 1, len(lines))
                       if ESTIMATE_NEAR_MISS_RE.match(lines[j])), None)
        if hidden is not None:
            problems.append({"line": unclosed + 1, "message": UNCLOSED_MESSAGE})
            win = {"line": hidden + 1, "text": lines[hidden], "kind": None}
    if win is None:
        return _empty("absent", problems)
    if win["kind"] is None:
        out = _empty("unreadable", problems)
        out.update(line=win["line"], text=win["text"])
        return out
    out = _empty("present", problems)
    est, tok = _classify(win["meta"], "est"), _classify(win["meta"], "tok")
    out.update(source=win["kind"], line=win["line"], text=win["text"], est=est,
               tok=tok, meta=win["meta"])
    if win["kind"] == "confirmed":
        earlier = [e for e in entries[:-1] if e["kind"] == "scope"]
        if earlier:
            sc = earlier[-1]
            s_est, s_tok = _classify(sc["meta"], "est"), _classify(sc["meta"], "tok")
            out["scope"] = {"line": sc["line"], "est": s_est, "tok": s_tok}
            out["changed"] = any(
                (a.get("class"), a.get("low"), a.get("high"))
                != (b.get("class"), b.get("low"), b.get("high"))
                for a, b in ((est, s_est), (tok, s_tok)))
    return out


def read_file(path) -> dict:
    """`read_estimate` of a file read as UTF-8 (errors replaced, newlines kept).
    Raises OSError when the file cannot be read."""
    with open(path, encoding="utf-8", errors="replace", newline="") as fh:
        return read_estimate(fh.read())


def _value(key: str, c: dict, block_problem_at: int | None) -> str:
    if c.get("class") == MEASURED[key]:
        return c["raw"]
    if block_problem_at is not None:
        # A fixed reason: the walk's own message can hold `;` and quotes.
        return f"not measured ({key} block problem at plan line {block_problem_at})"
    reason = REASONS.get(c.get("class"), "{key} is unparseable").format(key=key)
    return f"not measured ({reason})"


def classify_lines(value) -> dict:
    """The class of one line-bin value: {"raw", "class", "low", "high"}.

    absent (None), placeholder (`?` or `?<unit>`), lines (`N` or `N-M` after a
    strip, low <= high, ints) or unparseable (anything else, a non-str too)."""
    out = {"raw": value, "class": "unparseable", "low": None, "high": None}
    if value is None:
        out["class"] = "absent"
        return out
    if not isinstance(value, str):
        return out
    text = value.strip()
    if wbs_parser.ESTIMATE_PLACEHOLDER_RE.fullmatch(text):
        out["class"] = "placeholder"
        return out
    m = LINES_VALUE_RE.fullmatch(text)
    if m is None:
        return out
    lo = int(m.group("lo"))
    hi = lo if m.group("hi") is None else int(m.group("hi"))
    if lo > hi:
        return out
    out.update({"class": "lines", "low": lo, "high": hi})
    return out


def mid(low, high) -> Decimal:
    """The exact midpoint of two bounds."""
    lo, hi = Decimal(str(low)), Decimal(str(high))
    return _MID_CONTEXT.divide(_MID_CONTEXT.add(lo, hi), Decimal(2))


def mid_text(low, high) -> str:
    """The midpoint of two bounds as text: `625`, `6.5`, `7.25` (no exponent)."""
    m = mid(low, high)
    if m == m.to_integral_value():
        return str(int(m))
    return format(m.normalize(_MID_CONTEXT), "f")


def size_check(result: dict) -> tuple[int, str]:
    """Scope's gate on the deciding line (#937): (exit code, one line of text).

    0 with `size: prod:<P> tests:<T> docs:<D> other:<O> hours:<H>` (midpoints);
    1 `size absent: …` when the plan has no structured estimate; 3 `size
    incomplete: …` naming the unreadable line, the deciding line's first block
    problem, or every unmeasured value in the order est, the bins, tok."""
    status = result["status"]
    if status == "absent":
        return 1, SIZE_ABSENT
    if status == "unreadable":
        return 3, f"{SIZE_INCOMPLETE}estimate line unreadable at plan line {result['line']}"
    at = result["line"]
    hit = next((p for p in result["problems"] if p["line"] == at), None)
    if hit is not None:
        return 3, f"{SIZE_INCOMPLETE}block problem at plan line {at}: {hit['message']}"
    reasons = []
    est = result["est"]
    if est.get("class") != MEASURED["est"]:
        reasons.append(REASONS[est.get("class")].format(key="est"))
    meta = result["meta"] or {}
    bins = {}
    for key in BIN_KEYS:
        c = classify_lines(meta.get(key))
        bins[key] = c
        if c["class"] != "lines":
            reasons.append(REASONS[c["class"]].format(key=key))
    if result["tok"].get("class") == "unparseable":
        reasons.append("tok unparseable")
    if reasons:
        return 3, SIZE_INCOMPLETE + "; ".join(reasons)
    parts = [f"{k}:{mid_text(bins[k]['low'], bins[k]['high'])}" for k in BIN_KEYS]
    parts.append(f"hours:{mid_text(est['low'], est['high'])}")
    return 0, "size: " + " ".join(parts)


def impact_line(result: dict) -> str:
    """The impact step's comparison line, with `<agent wall>` and `<cost>` slots."""
    status = result["status"]
    if status == "absent":
        return f"{IMPACT_LABEL} no structured estimate"
    if status == "unreadable":
        return f"{IMPACT_LABEL} not measured (estimate line unreadable at plan line {result['line']})"
    # Only the block walk can report a problem on the deciding line itself.
    at = result["line"] if any(p["line"] == result["line"] for p in result["problems"]) else None
    if result["source"] == "scope":
        mark = "estimate not confirmed"
    elif result["changed"] is None:
        mark = "estimate confirmed, no scope line"
    elif result["changed"]:
        mark = "estimate confirmed, changed from scope"
    else:
        mark = "estimate confirmed, unchanged"
    return (f"{IMPACT_LABEL} agent time est {_value('est', result['est'], at)} "
            f"vs actual <agent wall>; tokens est {_value('tok', result['tok'], at)} "
            f"vs actual <cost> [{mark}; {INTERIM_NOTE}]")


def _parse_args(argv):
    ap = argparse.ArgumentParser(
        prog="plan-estimate",
        description="Read the structured estimate from a plan (imPlan.md).")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--json", action="store_true", help="print the result as JSON (default)")
    mode.add_argument("--impact-line", action="store_true",
                      help="print the impact step's comparison line")
    mode.add_argument("--size-check", action="store_true",
                      help="check the deciding line's four line bins and hours (#937)")
    ap.add_argument("path", help="the plan file")
    return ap.parse_args(argv)


def main(argv=None) -> int:
    try:
        if _LOAD_ERROR is not None:
            raise _LOAD_ERROR
        args = _parse_args(argv)
        try:
            result = read_file(args.path)
        except OSError as e:
            sys.stderr.write(f"plan-estimate: cannot read {args.path}: {e.strerror or e}\n")
            return 2
        code = EXIT_CODES[result["status"]]
        if args.size_check:
            code, out = size_check(result)
        elif args.impact_line:
            out = impact_line(result)
        else:
            out = json.dumps(result, ensure_ascii=False)
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")
        sys.stdout.write(out + "\n")
        sys.stdout.flush()
        return code
    except SystemExit:
        raise
    except BaseException as e:  # never let a crash read as `absent` (exit 1)
        sys.stderr.write(f"plan-estimate: internal error: {type(e).__name__}: {e}\n")
        return 4


if __name__ == "__main__":
    sys.exit(main())
