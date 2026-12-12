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
