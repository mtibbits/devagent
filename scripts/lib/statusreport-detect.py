#!/usr/bin/env python3
"""Detection heuristics for /devagent:statusreport (spec §14.4).

Each predicate takes an issue directory (Path or str) and returns bool
or an ancillary datum. The predicates are pure (no filesystem writes,
no network) so they are trivially unit-testable against fixture
directories.
"""

from __future__ import annotations

import re
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Optional

_LOG_RE = re.compile(
    r"^-\s+(?P<ts>\d{4}-\d{2}-\d{2} \d{2}:\d{2})\s+(?P<step>[a-zA-Z0-9_]+):\s+(?P<msg>.*)$"
)
_BLOCKING_RE = re.compile(r"(?P<count>\d+)\s+blocking", re.IGNORECASE)
_RECS_RE = re.compile(r"(?P<count>\d+)\s+recommendations?", re.IGNORECASE)
# #132: match a count + the "ambiguit" stem so both "1 ambiguity" and the
# canonical "N ambiguities" plural line are detected. Count-gated (see
# poorly_scoped) so a low count does not mis-flag a well-scoped issue.
_AMBIG_RE = re.compile(r"(?P<count>\d+)\s+ambiguit\w*", re.IGNORECASE)


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _parse_log_entries(checklist_path: Path) -> list[dict]:
    if not checklist_path.exists():
        return []
    entries: list[dict] = []
    in_log = False
    for line in checklist_path.read_text(encoding="utf-8").splitlines():
        if line.strip().startswith("## Log"):
            in_log = True
            continue
        if in_log and line.startswith("## "):
            in_log = False
            continue
        if not in_log:
            continue
        m = _LOG_RE.match(line)
        if not m:
            continue
        ts = datetime.strptime(m.group("ts"), "%Y-%m-%d %H:%M").replace(
            tzinfo=timezone.utc
        )
        entries.append(
            {"ts": ts, "step": m.group("step"), "message": m.group("msg")}
        )
    return entries


def is_stuck(issue_dir: Path | str) -> bool:
    return (Path(issue_dir) / "STUCK").exists()


def failed_redteam(issue_dir: Path | str) -> bool:
    """True when the last `redmr` entry that carries an `N blocking` count
    has N above 0. #930: entries without a count (hold.sh's hold line, the
    red final run's line) do not hide the last count."""
    entries = _parse_log_entries(Path(issue_dir) / "checklist.md")
    for e in reversed(entries):
        if e["step"] != "redmr":
            continue
        m = _BLOCKING_RE.search(e["message"])
        if m:
            return int(m.group("count")) > 0
    return False


def poorly_scoped(issue_dir: Path | str) -> bool:
    entries = _parse_log_entries(Path(issue_dir) / "checklist.md")
    for e in entries:
        if e["step"] != "scope":
            continue
        # #132: flag when more than 3 ambiguities surface — the same threshold
        # core-scope's "More than 3 ambiguities" halt rule uses (SKILL.md).
        m = _AMBIG_RE.search(e["message"])
        if m and int(m.group("count")) > 3:
            return True
        # Pre-existing recs signal: >= 3 (not > 3 like ambiguities above — recs
        # has no "more than 3" skill rule; the asymmetry is intentional).
        m = _RECS_RE.search(e["message"])
        if m and int(m.group("count")) >= 3:
            return True
    return False


def is_idle(issue_dir: Path | str, last_step: int, threshold_days: int = 7) -> bool:
    if last_step >= 24:
        return False
    entries = _parse_log_entries(Path(issue_dir) / "checklist.md")
    if not entries:
        return False
    most_recent = max(e["ts"] for e in entries)
    return (_now() - most_recent) > timedelta(days=threshold_days)


def completing_cleanup(entries: list[dict]) -> Optional[dict]:
    """The LAST `cleanup` entry with no later `cleanup_open` entry, or None.
    #749: cleanup logs its line before the devdoc commit; a failed close then
    logs `cleanup_open` and returns the row to [~], so an earlier `cleanup`
    line alone does not mean the issue closed."""
    done = None
    for e in entries:
        if e["step"] == "cleanup":
            done = e
        elif e["step"] == "cleanup_open":
            done = None
    return done


def is_completed(issue_dir: Path | str) -> bool:
    entries = _parse_log_entries(Path(issue_dir) / "checklist.md")
    return completing_cleanup(entries) is not None


def completion_timestamp(issue_dir: Path | str) -> Optional[datetime]:
    entries = _parse_log_entries(Path(issue_dir) / "checklist.md")
    done = completing_cleanup(entries)
    return done["ts"] if done else None


def inline_artifacts(issue_dir: Path | str) -> list[str]:
    """Checking-step artifacts whose FIRST line is 'context: inline' — a check
    run without a fresh context, invisible to the operator unless surfaced (#360).
    Scans BOTH the issue-dir root (preship.md by spec, review.md in recent
    practice live there) AND analysis/ — an analysis/-only scan would be vacuous.
    Returns dir-relative paths, sorted, deduped."""
    d = Path(issue_dir)
    seen: set = set()
    hits: list[str] = []
    for f in sorted(d.glob("*.md")) + sorted((d / "analysis").glob("*.md")):
        rel = str(f.relative_to(d))
        if rel in seen:
            continue
        seen.add(rel)
        try:
            with f.open(encoding="utf-8", errors="replace") as fh:
                first = fh.readline().strip()
        except OSError:
            continue
        if first == "context: inline":
            hits.append(rel)
    return hits
