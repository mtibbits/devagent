"""Tests for scripts/lib/efficiency.py (#1168): the /devagent:efficiency review library."""
import errno
import hashlib
import importlib.util
import json
import os
import re
import shutil
import stat
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
LIB = REPO / "scripts" / "lib" / "efficiency.py"
FIX = REPO / "tests" / "fixtures" / "efficiency"

spec = importlib.util.spec_from_file_location("efficiency_under_test", LIB)
eff = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = eff   # dataclasses look their module up here
spec.loader.exec_module(eff)

NOW = datetime(2026, 12, 1, 12, 0, tzinfo=timezone.utc)


# ---- helpers ---------------------------------------------------------------

def header(host="h", written="2026-12-01T10:00:00+00:00", issues="Issue-1", previous="(none)", status="open",
           nl="\n"):
    lines = ["---", f"host: {host}", f"written: {written}", f"issues: {issues}", f"previous: {previous}",
             f"status: {status}", "---"]
    return nl.join(lines) + nl


def put_review(devdoc: Path, folder: str, name: str, nl="\n", **kw) -> Path:
    p = devdoc / "EfficiencyReviews" / folder / name
    p.parent.mkdir(parents=True, exist_ok=True)
    kw.setdefault("host", folder)
    p.write_bytes((header(nl=nl, **kw) + nl + "# body" + nl).encode("utf-8"))
    return p


# ---- Task 1: host ----------------------------------------------------------

def test_host_env_override_wins():
    assert eff.resolve_host({"DEVAGENT_HOST_ID": "h"}, {"host_id": "x"}) == "h"


def test_host_from_archive_table():
    assert eff.resolve_host({}, {"host_id": "cfg"}) == "cfg"


def test_host_rule_is_imported_not_copied(monkeypatch):
    monkeypatch.setattr(eff.AT, "default_host_id", lambda hostname, osrelease: "patched")
    assert eff.resolve_host({}, None) == "patched"
    monkeypatch.setattr(eff.AT, "HOST_ID", re.compile("z"))
    with pytest.raises(eff.Refusal):
        eff.resolve_host({}, None)


@pytest.mark.parametrize("bad", ["..", ".", "a..b", "a/b", ""])
def test_host_refused(bad):
    with pytest.raises(eff.Refusal) as e:
        eff.resolve_host({"DEVAGENT_HOST_ID": bad}, None)
    assert 'without ".."' in str(e.value)


# ---- Task 1: closed issues -------------------------------------------------

def _closed_devdoc(tmp_path: Path) -> Path:
    d = tmp_path / "devdoc"
    shutil.copytree(FIX / "closed", d)
    (d / "Issue-6").mkdir()
    (d / "Issue-6" / "checklist.md").write_bytes(
        b"# Issue-6\r\n\r\n## Log\r\n- 2026-11-29 07:00  cleanup: closed\r\n")
    return d


def test_closed_issue_rules(tmp_path):
    got = eff.closed_issues(_closed_devdoc(tmp_path), NOW)
    assert "Issue-1" not in got                                   # cleanup then cleanup_open
    assert got["Issue-2"] == datetime(2026, 11, 25, 9, 30, tzinfo=timezone.utc)   # the later cleanup
    assert "Issue-Fork-3" in got
    assert "Issue-4" not in got                                   # now - 31 d
    assert "Issue-5" in got                                       # now - 29 d
    assert "Issue-6" in got                                       # CRLF checklist
    assert "Captures" not in got
    assert len(got) == 4


def test_closed_issue_rule_is_imported(tmp_path, monkeypatch):
    monkeypatch.setattr(eff.DETECT, "completing_cleanup", lambda entries: None)
    assert eff.closed_issues(_closed_devdoc(tmp_path), NOW) == {}


# ---- Task 1: headers -------------------------------------------------------

def test_header_roundtrip_lf_and_crlf(tmp_path):
    text = header(issues="Issue-9 Issue-1", previous="EfficiencyReviews/h-2/2026-12-01.md")
    h = eff.parse_header(text, "h")
    assert h == eff.Header(host="h", written=datetime(2026, 12, 1, 10, tzinfo=timezone.utc),
                           issues=("Issue-9", "Issue-1"), previous="EfficiencyReviews/h-2/2026-12-01.md",
                           status="open")
    assert eff.parse_header(eff.render_header(h)) == h
    crlf = header(issues="Issue-9 Issue-1", nl="\r\n")
    assert eff.parse_header(crlf, "h").issues == ("Issue-9", "Issue-1")
    p = tmp_path / "r.md"
    body = (crlf + "\r\n# body\r\n").encode()
    p.write_bytes(body)
    eff.set_status(p, "closed")
    after = p.read_bytes()
    assert after == body.replace(b"status: open\r\n", b"status: closed\r\n")
    assert after.count(b"\r\n") == body.count(b"\r\n")
    assert b"\n" not in after.replace(b"\r\n", b"")


@pytest.mark.parametrize("text", [
    "---\nhost: h\nwritten: 2026-12-01T10:00:00+00:00\nissues: Issue-1\nprevious: (none)\nstatus: open\n# body\n",
    "---\nwritten: 2026-12-01T10:00:00+00:00\nhost: h\nissues: Issue-1\nprevious: (none)\nstatus: open\n---\n",
    header(status="done"),
    header(written="2026-12-01T10:00:00"),
    header(issues=""),
    header(issues="1168"),
    header(host="h-2"),
], ids=["no-closing", "swapped", "status-done", "no-offset", "issues-empty", "issues-bare-number", "host-folder"])
def test_header_refused(text):
    assert eff.parse_header(text, "h") is None


def test_set_status_retries_a_refused_replace(tmp_path, monkeypatch):
    p = tmp_path / "r.md"
    p.write_text(header(), encoding="utf-8")
    real, calls = os.replace, []

    def flaky(a, b):
        calls.append(1)
        if len(calls) <= 2:
            raise PermissionError(errno.EACCES, "busy")
        return real(a, b)

    monkeypatch.setattr(eff.os, "replace", flaky)
    monkeypatch.setattr(eff, "REPLACE_PAUSE_S", 0)
    eff.set_status(p, "closed")
    assert len(calls) == 3
    assert "status: closed" in p.read_text(encoding="utf-8")
    assert not (tmp_path / "r.md.tmp").exists()


def test_set_status_gives_up_and_removes_tmp(tmp_path, monkeypatch):
    p = tmp_path / "r.md"
    p.write_text(header(), encoding="utf-8")
    before = p.read_bytes()

    def refuse(a, b):
        raise PermissionError(errno.EACCES, "busy")

    monkeypatch.setattr(eff.os, "replace", refuse)
    monkeypatch.setattr(eff, "REPLACE_PAUSE_S", 0)
    with pytest.raises(OSError):
        eff.set_status(p, "closed")
    assert p.read_bytes() == before
    assert not (tmp_path / "r.md.tmp").exists()


# ---- Task 1: reviews, coverage, previous -----------------------------------

def test_unparseable_review_refuses(tmp_path):
    d = tmp_path
    bad = d / "EfficiencyReviews" / "h" / "2026-12-01.md"
    bad.parent.mkdir(parents=True)
    bad.write_text("garbage\n", encoding="utf-8")
    (d / "EfficiencyReviews" / "README.md").write_text("x", encoding="utf-8")
    (d / "EfficiencyReviews" / "h" / "notes.txt").write_text("x", encoding="utf-8")
    (d / "EfficiencyReviews" / "a..b").mkdir()
    (d / "EfficiencyReviews" / "a..b" / "2026-12-01.md").write_text("garbage\n", encoding="utf-8")
    with pytest.raises(eff.Refusal) as e:
        eff.reviews(d, "h")
    assert "EfficiencyReviews/h/2026-12-01.md" in str(e.value)
    assert "fix or delete it" in str(e.value)


def test_other_hosts_unparseable_review_is_skipped_with_a_warning(tmp_path, capsys):
    bad = tmp_path / "EfficiencyReviews" / "h-2" / "2026-12-01.md"
    bad.parent.mkdir(parents=True)
    bad.write_text("garbage\n", encoding="utf-8")
    good = put_review(tmp_path, "h-2", "2026-12-02.md", status="closed", issues="Issue-7")
    got = eff.reviews(tmp_path, "h")
    assert [r.path for r in got] == [good]
    assert "EfficiencyReviews/h-2/2026-12-01.md" in capsys.readouterr().err


def test_bad_host_folder_is_ignored_silently(tmp_path, capsys):
    put_review(tmp_path, "a..b", "2026-12-01.md", status="closed", issues="Issue-7")
    assert eff.reviews(tmp_path, "h") == []
    assert capsys.readouterr().err == ""


def test_review_names(tmp_path):
    for name in ("2026-12-01.md", "2026-12-01-2.md", "2026-12-01-10.md", "2026-12-01-1.md", "2026-12-01-02.md",
                 "2026-12-1.md", "2026-12-01.md.tmp"):
        put_review(tmp_path, "h", name)
    got = sorted(r.key for r in eff.reviews(tmp_path, "h"))
    assert got == [("2026-12-01", 1), ("2026-12-01", 2), ("2026-12-01", 10)]


def test_coverage_only_closed_any_host(tmp_path):
    put_review(tmp_path, "h", "2026-12-01.md", issues="Issue-11",status="open")
    put_review(tmp_path, "h-2", "2026-12-01.md", issues="Issue-12", status="closed")
    assert eff.covered(eff.reviews(tmp_path, "h")) == {"Issue-12"}


def test_previous_review_rules(tmp_path):
    put_review(tmp_path, "h", "2026-11-01.md", status="closed", written="2026-11-01T10:00:00+00:00")
    b = put_review(tmp_path, "h-2", "2026-11-02.md", status="closed", written="2026-11-02T10:00:00+00:00")
    put_review(tmp_path, "h", "2026-11-03.md", status="open", written="2026-11-03T10:00:00+00:00")
    assert eff.previous_review(eff.reviews(tmp_path, "h")).path == b
    # equal written times: the greater rel path
    c = put_review(tmp_path, "h-3", "2026-11-02.md", status="closed", written="2026-11-02T10:00:00+00:00")
    assert eff.previous_review(eff.reviews(tmp_path, "h")).path == c
    assert eff.previous_review([]) is None


def test_previous_review_compares_times_not_strings(tmp_path):
    put_review(tmp_path, "a", "2026-12-01.md", status="closed", written="2026-12-01T10:00:00+05:00")   # 05:00Z
    later = put_review(tmp_path, "b", "2026-12-01.md", status="closed", written="2026-12-01T06:00:00+00:00")
    assert eff.previous_review(eff.reviews(tmp_path, "a")).path == later


def test_open_of_host(tmp_path):
    p = put_review(tmp_path, "h", "2026-12-01.md", status="open")
    rs = eff.reviews(tmp_path, "h")
    assert [r.path for r in eff.open_of_host(rs, "h")] == [p]
    assert eff.open_of_host(rs, "h-2") == []
