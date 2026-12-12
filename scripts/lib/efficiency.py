#!/usr/bin/env python3
"""Efficiency reviews of recently closed issues (#1168): the library behind scripts/efficiency.sh.

A review is <devdoc>/EfficiencyReviews/<host>/<YYYY-MM-DD>[-N].md. Its first seven lines are a
header naming the host, the UTC time it was written, the issues it covers, the previous review
and its status (open | closed). Coverage is the union of the issues of every CLOSED review in
every host's folder, so hosts that share devDoc share it.

    efficiency.py check  --devdoc <dir> --project <p>
    efficiency.py write  --devdoc <dir> --project <p> --last <N> --figures <file> [--no-calls]
    efficiency.py close  --devdoc <dir> --file <path>
    efficiency.py reopen --devdoc <dir> --file <path>

Exits: 0 done (or nothing to do), 1 refused or failed, 2 usage.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import re
import socket
import sys
import time
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent


def _load(name: str, file: str):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


DETECT = _load("_efficiency_detect", "statusreport-detect.py")     # the closed-issue rule (completing_cleanup)
AT = _load("_efficiency_archive", "archive-transcripts.py")         # the host rule and the [archive] table

WINDOW_DAYS = 30
REPLACE_TRIES = 5
REPLACE_PAUSE_S = 0.2
ISSUE_DIR_RE = re.compile(r"Issue(-Fork)?-\d+")
REVIEW_NAME_RE = re.compile(r"(\d{4}-\d{2}-\d{2})(?:-([2-9]|[1-9]\d+))?\.md")
HEADER_RES = (
    re.compile(r"host: (.+)"),
    re.compile(r"written: (\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2})"),
    re.compile(r"issues: (Issue(?:-Fork)?-\d+(?: Issue(?:-Fork)?-\d+)*)"),
    re.compile(r"previous: (\(none\)|EfficiencyReviews/[^/]+/\d{4}-\d{2}-\d{2}(?:-\d+)?\.md)"),
    re.compile(r"status: (open|closed)"),
)


class Refusal(Exception):
    """A refusal: exit 1 with the message, nothing changed."""


def warn(msg: str):
    print(msg, file=sys.stderr)


# ---- host and archive --------------------------------------------------------

def resolve_host(environ, table) -> str:
    """DEVAGENT_HOST_ID when set (even empty), else [archive].host_id, else archive-transcripts' default."""
    if "DEVAGENT_HOST_ID" in environ:
        host = environ["DEVAGENT_HOST_ID"]
    elif table and "host_id" in table:
        host = table["host_id"]
    else:
        host = AT.default_host_id(socket.gethostname(), AT.OSRELEASE)
    if not isinstance(host, str) or not AT.HOST_ID.fullmatch(host):
        raise Refusal(f'efficiency: host id must match [A-Za-z0-9._-]+, without ".." and not ".": {host}')
    return host


def archive_table():
    try:
        return AT.load_table(AT.config_path())
    except AT.Refusal as e:
        raise Refusal(f"efficiency: {e}") from None


def archive_dir(table) -> str:
    """The configured transcript archive, or "" when none is configured, it does not resolve, or its
    directory is missing (as actuals.py does: a missing archive is skipped, never fatal)."""
    if not AT.configured(table):
        return ""
    try:
        tdir, _host, _ = AT.resolve(table)
    except AT.Refusal as e:
        warn(f"efficiency: transcript archive skipped: {e}")
        return ""
    if not Path(tdir).is_dir():
        warn(f"efficiency: transcript archive skipped: no archive dir {tdir}")
        return ""
    return tdir


# ---- closed issues -----------------------------------------------------------

def closed_issues(devdoc: Path, now: datetime) -> dict[str, datetime]:
    """Issue dirs closed by cleanup (the imported completing_cleanup rule) within WINDOW_DAYS of now."""
    out = {}
    for d in sorted(Path(devdoc).iterdir()):
        if not d.is_dir() or not ISSUE_DIR_RE.fullmatch(d.name):
            continue
        done = DETECT.completing_cleanup(DETECT._parse_log_entries(d / "checklist.md"))
        if done and now - done["ts"] <= timedelta(days=WINDOW_DAYS):
            out[d.name] = done["ts"]
    return out


# ---- headers -----------------------------------------------------------------

@dataclass(frozen=True)
class Header:
    host: str
    written: datetime
    issues: tuple
    previous: str
    status: str


def render_header(h: Header, nl: str = "\n") -> str:
    lines = ["---", f"host: {h.host}", f"written: {h.written.isoformat()}", f"issues: {' '.join(h.issues)}",
             f"previous: {h.previous}", f"status: {h.status}", "---"]
    return nl.join(lines) + nl


def _lines(text: str, n: int) -> list[str] | None:
    """The first n lines with their line ending stripped (one trailing \\r too), or None if fewer."""
    parts = text.split("\n", n)
    if len(parts) <= n:
        return None
    return [p[:-1] if p.endswith("\r") else p for p in parts[:n]]


def parse_header(text: str, folder: str | None = None) -> Header | None:
    lines = _lines(text, 7)
    if lines is None or lines[0] != "---" or lines[6] != "---":
        return None
    vals = []
    for rx, line in zip(HEADER_RES, lines[1:6]):
        m = rx.fullmatch(line)
        if not m:
            return None
        vals.append(m.group(1))
    host, written, issues, previous, status = vals
    if not AT.HOST_ID.fullmatch(host) or (folder is not None and host != folder):
        return None
    try:
        when = datetime.fromisoformat(written)
    except ValueError:
        return None
    return Header(host, when, tuple(issues.split(" ")), previous, status)


def _replace(tmp: Path, path: Path):
    """os.replace, retried a bounded number of times on a refusal (Windows and WSL /mnt/c hold files open)."""
    for attempt in range(REPLACE_TRIES):
        try:
            os.replace(tmp, path)
            return
        except PermissionError:
            if attempt == REPLACE_TRIES - 1:
                raise
            time.sleep(REPLACE_PAUSE_S)


def set_status(path: Path, status: str):
    """Rewrite only line 6 (status), keeping its line ending and the file's mode."""
    path = Path(path)
    data = path.read_bytes()
    lines = data.split(b"\n", 6)
    if len(lines) < 7 or not re.fullmatch(rb"status: (open|closed)\r?", lines[5]):
        raise Refusal(f"efficiency: cannot read the header of {path}")
    cr = b"\r" if lines[5].endswith(b"\r") else b""
    lines[5] = b"status: " + status.encode() + cr
    tmp = path.with_name(path.name + ".tmp")
    mode = os.stat(path).st_mode & 0o7777
    try:
        with open(tmp, "wb") as f:
            f.write(b"\n".join(lines))
        os.chmod(tmp, mode)
        _replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


# ---- reviews -----------------------------------------------------------------

@dataclass(frozen=True)
class Review:
    path: Path
    rel: str
    folder: str
    key: tuple
    header: Header


def review_key(name: str) -> tuple | None:
    m = REVIEW_NAME_RE.fullmatch(name)
    if not m:
        return None
    return (m.group(1), int(m.group(2) or 1))


def reviews(devdoc: Path, host: str) -> list[Review]:
    """Every review-named file under <devdoc>/EfficiencyReviews/<host-id>/. This host's unparseable
    review refuses (fail closed); another host's is skipped with a warning: it covers nothing and is
    never a previous review."""
    root = Path(devdoc) / "EfficiencyReviews"
    out = []
    if not root.is_dir():
        return out
    for folder in sorted(root.iterdir()):
        if not folder.is_dir() or not AT.HOST_ID.fullmatch(folder.name):
            continue
        for f in sorted(folder.iterdir()):
            key = review_key(f.name)
            if key is None or not f.is_file():
                continue
            rel = f"EfficiencyReviews/{folder.name}/{f.name}"
            h = parse_header(f.read_text(encoding="utf-8", errors="replace"), folder.name)
            if h is None:
                if folder.name == host:
                    raise Refusal(f"efficiency: cannot read the header of {rel}; fix or delete it")
                warn(f"efficiency: skipped {rel}: its header does not parse (it covers nothing)")
                continue
            out.append(Review(f, rel, folder.name, key, h))
    return out


def covered(rs: list[Review]) -> set[str]:
    return {i for r in rs if r.header.status == "closed" for i in r.header.issues}


def open_of_host(rs: list[Review], host: str) -> list[Review]:
    return sorted((r for r in rs if r.folder == host and r.header.status == "open"), key=lambda r: r.key)


def previous_review(rs: list[Review]) -> Review | None:
    closed = [r for r in rs if r.header.status == "closed"]
    return max(closed, key=lambda r: (r.header.written, r.rel)) if closed else None


# ---- figures (cost-report --project <p> --time --json, #1167's keys) ----------

KINDS = ("model", "tests", "ci", "devagent", "git", "agents", "other")
KIND_FIELDS = ("model_main", "model_sub", "tests", "ci", "devagent", "git", "agents", "other")
KIND_LABELS = ("model (main)", "model (subagents)", "tests", "ci", "devagent", "git", "agents", "other")
MIN_BUSY_S = 180   # #1167's floor: below it a rate is noise
STEP_COLUMNS = ("step", "busy h", "main model h", "sub model h", "tests h", "ci h", "devagent h", "git h",
                "agents h", "other h", "M tokens", "M/busy h", "busy share", "token share")
NEEDS_1167 = 'this needs #1167 ("Report per-step time and labelled waits in cost-report")'


def read_figures(path: Path, project: str):
    """({issue: object}, time_rule) of cost-report's JSON Lines, keeping only <project>/<Issue-N> objects."""
    objs, rule = {}, None
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            if not line.strip():
                continue
            try:
                o = json.loads(line)
            except ValueError:
                o = None
            if not isinstance(o, dict):
                raise Refusal(f"efficiency: cost-report output line {n} is not a JSON object")
            issue = o.get("issue")
            if o.get("project") != project or not isinstance(issue, str) or not ISSUE_DIR_RE.fullmatch(issue):
                continue
            if not isinstance(o.get("steps"), dict) or not isinstance(o.get("time_rule"), dict):
                raise Refusal(f"efficiency: cost-report gave {project}/{issue} no per-step figures (steps) - "
                              f"{NEEDS_1167}")
            if rule is not None and o["time_rule"] != rule:
                raise Refusal(f"efficiency: cost-report gave {project} pairs with different time_rule values")
            rule = o["time_rule"]
            objs[issue] = o
    return objs, rule


def window(closed: dict, covered_ids: set, measured: set, last: int):
    """(win, not_measured, waiting): the uncovered closed issues with figures, newest first, cut at last."""
    def newest_first(ids):
        return sorted(ids, key=lambda i: (-closed[i].timestamp(), i))
    uncovered = set(closed) - covered_ids
    ready = newest_first(uncovered & measured)
    return ready[:last], newest_first(uncovered - measured), ready[last:]


def step_rows(objs: list):
    """(rows, totals): per step, seconds and tokens summed over objs; rows by busy descending, then name."""
    def zero(step):
        return {"step": step, "busy": 0.0, "tokens": 0.0, **{k: 0.0 for k in KIND_FIELDS}}
    acc, totals = {}, zero("**total**")
    for o in objs:
        for step, s in o["steps"].items():
            r = acc.setdefault(step, zero(step))
            kinds = s["busy_by_kind_s"]
            add = {"busy": s["agent_busy_s"], "tokens": s["total"],
                   "model_main": kinds["main"]["model"], "model_sub": kinds["subagents"]["model"]}
            for k in KINDS[1:]:
                add[k] = kinds["main"][k] + kinds["subagents"][k]
            for k, v in add.items():
                r[k] += v
                totals[k] += v
    rows = sorted(acc.values(), key=lambda r: (-r["busy"], r["step"]))
    return rows, totals


def _h(s: float) -> str:
    return f"{s / 3600:.2f}"


def _share(x: float, total: float) -> str:
    return f"{100 * x / total:.1f}%" if total else "-"


def row_cells(r: dict, totals: dict) -> list[str]:
    rate = f"{r['tokens'] / 1e6 / (r['busy'] / 3600):.2f}" if r["busy"] >= MIN_BUSY_S else "-"
    return ([r["step"], _h(r["busy"])] + [_h(r[k]) for k in KIND_FIELDS]
            + [f"{r['tokens'] / 1e6:.2f}", rate, _share(r["busy"], totals["busy"]),
               _share(r["tokens"], totals["tokens"])])


FINDINGS_HEADINGS = (
    "### 1. Which kind of waiting (not `model`) took the most busy time, in which steps, and what would cut it?",
    "### 2. Which step spent the most tokens per busy hour, and is that warranted?",
    "### 3. What moved since the previous review, and did its proposals help?",
    "### 4. Proposals",
)
PLACEHOLDER = "(answer here)"


def render(project, host, now, win, not_measured, time_rule, rows, totals, previous) -> str:
    """The review file: header, figures and the four Findings questions with placeholders."""
    written = now.astimezone(timezone.utc).replace(microsecond=0)
    prev_rel = previous.rel if previous else "(none)"
    head = render_header(Header(host, written, tuple(win), prev_rel, "open"))
    mins = ", ".join(f"{k} {time_rule[k + '_s'] / 60:g} min" for k in ("idle_gap", "tool_gap", "attention_cap"))
    def table_row(cells):
        return "| " + " | ".join(cells) + " |"
    out = [f"# Efficiency review: {project}, {written.date().isoformat()} ({host})", "",
           f"Covered (newest first): {', '.join(win)}",
           f"Not measured on this host: {', '.join(not_measured) if not_measured else '(none)'}",
           f"Time rule: {mins}", "", "## Per step", "",
           table_row(STEP_COLUMNS), "|---|" + "---:|" * (len(STEP_COLUMNS) - 1)]
    out += [table_row(row_cells(r, totals)) for r in rows]
    out += [table_row(row_cells(totals, totals)), "", "## Totals by kind", "",
            "| kind | hours | share of busy |", "|---|---:|---:|"]
    out += [table_row([label, _h(totals[k]), _share(totals[k], totals["busy"])])
            for label, k in zip(KIND_LABELS, KIND_FIELDS)]
    out += [table_row(["busy", _h(totals["busy"]), "100.0%" if totals["busy"] else "-"]), "",
            f"Tokens: {totals['tokens'] / 1e6:.2f} M input-token equivalents", "", "## Previous review", "",
            f"Previous review: {previous.rel}" if previous else "This is the first review.", "", "## Findings"]
    for q in FINDINGS_HEADINGS:
        out += ["", q, PLACEHOLDER]
    return head + "\n" + "\n".join(out) + "\n"


def create_exclusive(folder: Path, date: str, text: str, before=None) -> Path:
    """Publish text at <folder>/<date>.md, else <date>-2.md, -3, ...: written to a temp name outside the
    review pattern, then hard-linked into place (atomic, never over an existing file), mode 0666 & ~umask."""
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    tmp = folder / f".efficiency-{os.getpid()}-{time.time_ns()}.tmp"
    fd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY | getattr(os, "O_BINARY", 0), 0o666)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(text.encode("utf-8"))
        n = 1
        while True:
            path = folder / (f"{date}.md" if n == 1 else f"{date}-{n}.md")
            if before is not None:
                before(path)
            try:
                os.link(tmp, path)
                return path
            except FileExistsError:
                n += 1
    finally:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
