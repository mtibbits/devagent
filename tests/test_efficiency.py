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


# ---- Task 2: figures -------------------------------------------------------

def _figs(tmp_path, lines):
    p = tmp_path / "figs.jsonl"
    p.write_text("".join((l if isinstance(l, str) else json.dumps(l)) + "\n" for l in lines), encoding="utf-8")
    return p


def test_read_figures_keeps_only_project_pairs():
    objs, rule = eff.read_figures(FIX / "figures.jsonl", "p")
    assert set(objs) == {"Issue-1", "Issue-9", "Issue-2"}
    objs, _ = eff.read_figures(FIX / "figures.jsonl", "q")
    assert set(objs) == {"Issue-2"}
    assert rule == {"attention_cap_s": 900, "idle_gap_s": 300, "tool_gap_s": 3600}


def test_read_figures_keeps_only_issue_ids(tmp_path):
    base = json.loads((FIX / "figures.jsonl").read_text(encoding="utf-8").splitlines()[0])
    lines = [dict(base, issue="Issue-1"), dict(base, project="(no project)"), dict(base, project="q"),
             dict(base, issue="(no issue)"), dict(base, issue="Issue-9")]
    objs, _ = eff.read_figures(_figs(tmp_path, lines), "p")
    assert set(objs) == {"Issue-1", "Issue-9"}


def test_read_figures_refuses_no_steps(tmp_path):
    base = json.loads((FIX / "figures.jsonl").read_text(encoding="utf-8").splitlines()[0])
    nosteps = {k: v for k, v in base.items() if k != "steps"}
    with pytest.raises(eff.Refusal) as e:
        eff.read_figures(_figs(tmp_path, [nosteps]), "p")
    assert "#1167" in str(e.value) and "p/Issue-1" in str(e.value)
    eff.read_figures(_figs(tmp_path, [dict(nosteps, project="(no project)")]), "p")   # not kept: no raise


def test_read_figures_refuses_bad_line(tmp_path):
    base = json.loads((FIX / "figures.jsonl").read_text(encoding="utf-8").splitlines()[0])
    with pytest.raises(eff.Refusal) as e:
        eff.read_figures(_figs(tmp_path, [base, "[1]"]), "p")
    assert "line 2 " in str(e.value)


def test_read_figures_refuses_mixed_time_rules(tmp_path):
    base = json.loads((FIX / "figures.jsonl").read_text(encoding="utf-8").splitlines()[0])
    other = dict(base, issue="Issue-5", time_rule=dict(base["time_rule"], idle_gap_s=60))
    with pytest.raises(eff.Refusal) as e:
        eff.read_figures(_figs(tmp_path, [base, other]), "p")
    assert "time_rule" in str(e.value)


# ---- Task 2: window --------------------------------------------------------

def _d(n):
    return datetime(2026, 11, n, tzinfo=timezone.utc)


def test_window_rules():
    closed = {"A": _d(5), "B": _d(4), "C": _d(3), "D": _d(2), "E": _d(1)}
    win, not_measured, waiting = eff.window(closed, {"B"}, {"A", "C", "D", "F"}, 2)
    assert win == ["A", "C"]
    assert waiting == ["D"]
    assert not_measured == ["E"]


def test_window_ties_by_name():
    closed = {"Issue-2": _d(5), "Issue-1": _d(5)}
    assert eff.window(closed, set(), {"Issue-1", "Issue-2"}, 10)[0] == ["Issue-1", "Issue-2"]


def test_window_covered_elsewhere_small_object():
    win, not_measured, waiting = eff.window({"X": _d(5)}, {"X"}, {"X"}, 10)
    assert (win, not_measured, waiting) == ([], [], [])


# ---- Task 2: sums ----------------------------------------------------------

def _win_objs():
    objs, _ = eff.read_figures(FIX / "figures.jsonl", "p")
    return [objs["Issue-1"], objs["Issue-9"]]


def test_step_sums_hand_computed():
    rows, totals = eff.step_rows(_win_objs())
    by = {r["step"]: r for r in rows}
    assert set(by) == {"draftmr", "implement", "quality"}            # onlyin2 is Issue-2's, outside the window
    cells = dict(zip(eff.STEP_COLUMNS, eff.row_cells(by["draftmr"], totals)))
    # draftmr: Issue-1 3600 s + Issue-9 1800 s busy; main model 1800+900; sub model 900+300;
    # tests 600; agents 300+300; git 300; tokens 3.0M + 1.5M.
    assert cells["busy h"] == "1.50"
    assert cells["main model h"] == "0.75"
    assert cells["sub model h"] == "0.33"
    assert cells["tests h"] == "0.17"
    assert cells["agents h"] == "0.17"
    assert cells["git h"] == "0.08"
    assert cells["M tokens"] == "4.50"
    assert cells["M/busy h"] == "3.00"
    # busy total 3600+7200+1800+120 = 12720 s; draftmr 5400/12720 = 42.45%; tokens 4.5/(4.5+6.0+0.5) = 40.9%
    assert cells["busy share"] == "42.5%"
    assert cells["token share"] == "40.9%"
    assert [r["step"] for r in rows] == ["implement", "draftmr", "quality"]   # busy descending


def test_kind_columns_add_up():
    rows, totals = eff.step_rows(_win_objs())
    for r in rows + [totals]:
        assert sum(r[k] for k in eff.KIND_FIELDS) == r["busy"]
        cells = dict(zip(eff.STEP_COLUMNS, eff.row_cells(r, totals)))
        shown = sum(float(cells[c]) for c in eff.STEP_COLUMNS[2:10])
        assert abs(shown - float(cells["busy h"])) <= 0.01 * 8


def _one_step(busy, tokens=1000000):
    return {"steps": {"s": {"agent_busy_s": busy, "total": tokens,
                            "busy_by_kind_s": {"main": {k: 0 for k in eff.KINDS},
                                               "subagents": {k: 0 for k in eff.KINDS}}}}}


def test_rate_floor():
    for busy, want in ((179.99, "-"), (180, "20.00")):
        rows, totals = eff.step_rows([_one_step(busy)])
        assert dict(zip(eff.STEP_COLUMNS, eff.row_cells(rows[0], totals)))["M/busy h"] == want


def test_zero_totals():
    rows, totals = eff.step_rows([_one_step(0, 0)])
    cells = dict(zip(eff.STEP_COLUMNS, eff.row_cells(rows[0], totals)))
    assert cells["busy share"] == "-" and cells["token share"] == "-" and cells["M/busy h"] == "-"
    text = eff.render("p", "h", NOW, ["Issue-1"], [], {"idle_gap_s": 300, "tool_gap_s": 3600,
                      "attention_cap_s": 900}, rows, totals, None)
    assert "| busy | 0.00 | - |" in text


# ---- Task 2: layout --------------------------------------------------------

RULE = {"attention_cap_s": 900, "idle_gap_s": 300, "tool_gap_s": 3600}


def _render(previous=None):
    rows, totals = eff.step_rows(_win_objs())
    return eff.render("p", "h", NOW, ["Issue-9", "Issue-1"], ["Issue-3"], RULE, rows, totals, previous)


def test_render_layout():
    text = _render()
    lines = text.split("\n")
    assert lines[:7] == ["---", "host: h", "written: 2026-12-01T12:00:00+00:00", "issues: Issue-9 Issue-1",
                         "previous: (none)", "status: open", "---"]
    assert lines[7] == ""
    assert lines[8] == "# Efficiency review: p, 2026-12-01 (h)"
    assert "Covered (newest first): Issue-9, Issue-1" in lines
    assert "Not measured on this host: Issue-3" in lines
    assert "Time rule: idle_gap 5 min, tool_gap 60 min, attention_cap 15 min" in lines
    assert ("| step | busy h | main model h | sub model h | tests h | ci h | devagent h | git h | agents h "
            "| other h | M tokens | M/busy h | busy share | token share |") in lines
    for q in eff.FINDINGS_HEADINGS:
        i = lines.index(q)
        assert lines[i + 1] == "(answer here)"
    assert lines.count("(answer here)") == 4
    assert "This is the first review." in lines
    assert "Tokens: 11.00 M input-token equivalents" in lines
    assert text.endswith("\n") and not text.endswith("\n\n")
    assert eff.parse_header(text, "h") is not None


def test_render_names_previous(tmp_path):
    prev = put_review(tmp_path, "h-2", "2026-12-01.md", status="closed")
    text = _render(eff.reviews(tmp_path, "h")[0])
    assert "Previous review: EfficiencyReviews/h-2/2026-12-01.md" in text.split("\n")
    assert "previous: EfficiencyReviews/h-2/2026-12-01.md" in text.split("\n")
    assert prev.exists()


def test_render_none_measured_line():
    rows, totals = eff.step_rows(_win_objs())
    text = eff.render("p", "h", NOW, ["Issue-1"], [], RULE, rows, totals, None)
    assert "Not measured on this host: (none)" in text.split("\n")


# ---- Task 2: exclusive create ----------------------------------------------

def test_create_exclusive_numbering(tmp_path):
    folder = tmp_path / "EfficiencyReviews" / "h"
    folder.mkdir(parents=True)
    (folder / "2026-12-01.md").write_text("x", encoding="utf-8")
    p = eff.create_exclusive(folder, "2026-12-01", "body\n")
    assert p.name == "2026-12-01-2.md" and p.read_text(encoding="utf-8") == "body\n"
    assert not os.stat(p).st_mode & 0o111
    p3 = eff.create_exclusive(folder, "2026-12-01", "three\n")
    assert p3.name == "2026-12-01-3.md"
    assert sorted(f.name for f in folder.iterdir()) == ["2026-12-01-2.md", "2026-12-01-3.md", "2026-12-01.md"]


def test_create_exclusive_race(tmp_path):
    folder = tmp_path / "f"
    calls = []

    def before(path):
        calls.append(path.name)
        if len(calls) == 1:
            (folder / "2026-12-01.md").write_text("theirs", encoding="utf-8")

    p = eff.create_exclusive(folder, "2026-12-01", "mine\n", before=before)
    assert p.name == "2026-12-01-2.md"
    assert (folder / "2026-12-01.md").read_text(encoding="utf-8") == "theirs"
    assert calls == ["2026-12-01.md", "2026-12-01-2.md"]
    assert sorted(f.name for f in folder.iterdir()) == ["2026-12-01-2.md", "2026-12-01.md"]
