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


def test_read_figures_refuses_a_missing_key_by_name(tmp_path):
    base = json.loads((FIX / "figures.jsonl").read_text(encoding="utf-8").splitlines()[0])
    step = next(iter(base["steps"]))
    def drop(path):
        o = json.loads(json.dumps(base))
        *head, last = path
        d = o
        for k in head:
            d = d[k]
        del d[last]
        return o
    for path in (("time_rule", "tool_gap_s"), ("steps", step, "agent_busy_s"), ("steps", step, "total"),
                 ("steps", step, "busy_by_kind_s"), ("steps", step, "busy_by_kind_s", "subagents"),
                 ("steps", step, "busy_by_kind_s", "main", "git")):
        with pytest.raises(eff.Refusal) as e:
            eff.read_figures(_figs(tmp_path, [drop(path)]), "p")
        assert ".".join(path) in str(e.value) and "#1167" in str(e.value), (path, str(e.value))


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


# ---- Task 3: Findings ------------------------------------------------------

ANSWERS = ["`tests` took 0.17 h, in draftmr; run fewer suites.", "draftmr at 3.00 M per busy hour; warranted.",
           "This is the first review."]


def answered(text, props=("- No proposal: nothing stood out",), nl="\n"):
    out, n = [], 0
    for line in text.split("\n"):
        if line == "(answer here)":
            out += [ANSWERS[n]] if n < 3 else list(props)
            n += 1
        else:
            out.append(line)
    return nl.join(out)


def _valid(props=("- No proposal: nothing stood out",)):
    return answered(_render(), props)


def test_table_steps():
    assert eff.table_steps(_render()) == {"implement", "draftmr", "quality"}


@pytest.mark.parametrize("props", [
    ("- No proposal: nothing stood out",),
    ("- Proposal: batch the suites (row: draftmr, tokens)", "- Proposal: cache the model reads (row: implement, model)"),
], ids=["no-proposal", "tokens+model"])
def test_findings_ok(props):
    text = _valid(props)
    assert eff.findings_problem(text, eff.table_steps(text)) is None


def test_findings_ok_no_step_row():
    objs = [{"steps": {"(no step)": _one_step(3600)["steps"]["s"]}}]
    rows, totals = eff.step_rows(objs)
    text = answered(eff.render("p", "h", NOW, ["Issue-1"], [], RULE, rows, totals, None),
                    ("- Proposal: look at it (row: (no step), other)",))
    assert eff.findings_problem(text, eff.table_steps(text)) is None


H = eff.FINDINGS_HEADINGS
OK1 = "- Proposal: batch the suites (row: draftmr, tokens)"


@pytest.mark.parametrize("edit, fragment", [
    (lambda t: t.replace(H[2] + "\n", ""), "missing heading 3"),
    (lambda t: t.replace(ANSWERS[1], "(answer here)"), "placeholder left under heading 2"),
    (lambda t: t.replace(ANSWERS[0], ""), "empty answer under heading 1"),
    (lambda t: t.replace("- No proposal: nothing stood out", "batch the suites"), "line under heading 4 is in neither form"),
    (lambda t: t.replace("- No proposal: nothing stood out", "- Proposal:  (row: draftmr, tokens)"), "empty capture title"),
    (lambda t: t.replace("- No proposal: nothing stood out", "- Proposal: go (row: draftmr, speed)"), "column 'speed' is not one of"),
    (lambda t: t.replace("- No proposal: nothing stood out", "- No proposal: none\n" + OK1), "No proposal beside a proposal"),
    (lambda t: t.replace("- No proposal: nothing stood out", "\n".join([OK1] * 4)), "more than three proposals"),
    (lambda t: t.replace("- No proposal: nothing stood out", "- Proposal: go (row: x, tokens)"), "step 'x' is not in the per-step table"),
    (lambda t: t.replace("- No proposal: nothing stood out", "- Proposal: go (row: step, model)"), "step 'step' is not in the per-step table"),
    (lambda t: t.replace(ANSWERS[1], ANSWERS[1] + "\n### an extra heading"), "unexpected heading"),
    (lambda t: t.replace(ANSWERS[1], ANSWERS[1] + "\n## Another section"), "unexpected heading"),
    (lambda t: t.replace(H[1], "TMP").replace(H[2], H[1]).replace("TMP", H[2]), "unexpected heading"),
    (lambda t: t.replace("- No proposal: nothing stood out", ""), "empty answer under heading 4"),
], ids=["missing-3", "placeholder-2", "empty-1", "neither-form", "empty-title", "bad-column", "no-proposal-beside",
        "four-proposals", "unknown-step", "header-row-step", "extra-h3", "extra-h2", "out-of-order", "empty-4"])
def test_findings_refused(edit, fragment):
    text = edit(_valid())
    got = eff.findings_problem(text, eff.table_steps(text))
    assert got is not None and fragment in got


def test_findings_crlf():
    text = _valid().replace("\n", "\r\n")
    assert eff.findings_problem(text, eff.table_steps(text)) is None


# ---- Task 3: CLI -----------------------------------------------------------

@pytest.fixture
def cli_env(tmp_path, monkeypatch):
    monkeypatch.setenv("DEVAGENT_HOST_ID", "h")
    monkeypatch.setenv("DA_HOME", str(tmp_path / "home"))   # no config.toml: no archive
    d = tmp_path / "devdoc"
    d.mkdir()
    return d


def _run(argv, capsys):
    rc = eff.main(argv)
    out = capsys.readouterr()
    return rc, out.out, out.err


def _sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def _put_text(devdoc, folder, name, text):
    p = devdoc / "EfficiencyReviews" / folder / name
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(text.encode("utf-8"))
    return p


def test_cli_missing_devdoc_refuses(cli_env, capsys, tmp_path):
    for cmd in ("check", "write"):
        extra = ["--last", "10", "--figures", str(tmp_path / "f.jsonl")] if cmd == "write" else []
        rc, out, err = _run([cmd, "--devdoc", str(tmp_path / "nosuch"), "--project", "p"] + extra, capsys)
        assert rc == 1 and "efficiency: devdoc_dir " in err and "is not a directory" in err and not out


def test_cli_close_refusals(cli_env, capsys, tmp_path):
    good = _valid()
    cases = [
        (_put_text(cli_env, "h", "x", good).parent.parent.parent / "outside.md", "not a review of this host"),
        (_put_text(cli_env, "h-2", "2026-12-01.md", good.replace("host: h", "host: h-2")), "not a review of this host"),
        (_put_text(cli_env, "h", "2026-12-1.md", good), "not a review of this host"),
        (_put_text(cli_env, "h", "2026-12-02.md", "garbage\n"), "cannot read the header"),
        (_put_text(cli_env, "h", "2026-12-03.md", good.replace("status: open", "status: closed")), "already closed"),
        (_put_text(cli_env, "h", "2026-12-04.md", _render()), "placeholder left under heading 1"),
    ]
    cases[0][0].write_text(good, encoding="utf-8")
    for path, why in cases:
        before = _sha(path)
        rc, out, err = _run(["close", "--devdoc", str(cli_env), "--file", str(path)], capsys)
        assert rc == 1, path
        assert why in err, (path, err)
        assert _sha(path) == before


def test_cli_close_reopen_crlf(cli_env, capsys):
    p = _put_text(cli_env, "h", "2026-12-01.md", _valid().replace("\n", "\r\n"))
    crlf = p.read_bytes().count(b"\r\n")
    rc, out, err = _run(["close", "--devdoc", str(cli_env), "--file", str(p)], capsys)
    assert rc == 0, err
    assert out.strip() == "EfficiencyReviews/h/2026-12-01.md"
    assert eff.parse_header(p.read_text(encoding="utf-8"), "h").status == "closed"
    assert _run(["reopen", "--devdoc", str(cli_env), "--file", str(p)], capsys)[0] == 0
    assert eff.parse_header(p.read_text(encoding="utf-8"), "h").status == "open"
    before = _sha(p)
    assert _run(["reopen", "--devdoc", str(cli_env), "--file", str(p)], capsys)[0] == 0   # no-op on open
    assert _sha(p) == before
    assert p.read_bytes().count(b"\r\n") == crlf


def test_cli_close_check_writes_nothing(cli_env, capsys):
    p = _put_text(cli_env, "h", "2026-12-01.md", _valid())
    before = _sha(p)
    rc, out, err = _run(["close", "--check", "--devdoc", str(cli_env), "--file", str(p)], capsys)
    assert rc == 0, err
    assert out.strip() == "EfficiencyReviews/h/2026-12-01.md"
    assert _sha(p) == before
    q = _put_text(cli_env, "h", "2026-12-02.md", _render())
    rc, out, err = _run(["close", "--check", "--devdoc", str(cli_env), "--file", str(q)], capsys)
    assert rc == 1 and "placeholder left under heading 1" in err and not out


def test_cli_usage(cli_env, capsys):
    assert _run(["frobnicate"], capsys)[0] == 2
    assert _run(["check", "--project", "p"], capsys)[0] == 2


def _closed_issue(devdoc, issue, when):
    d = devdoc / issue
    d.mkdir()
    (d / "checklist.md").write_text(f"# {issue}\n\n## Log\n- {when:%Y-%m-%d %H:%M}  cleanup: closed\n",
                                    encoding="utf-8")


def _recent(days):
    return datetime.now(timezone.utc).replace(second=0, microsecond=0) - timedelta(days=days)


def test_cli_check_scan_and_open_refusal(cli_env, capsys):
    rc, out, _ = _run(["check", "--devdoc", str(cli_env), "--project", "p"], capsys)
    assert rc == 0
    assert out.splitlines() == ["host=h", "archive=", "scan=no",
                                "reason=no issue closed in the last 30 days is uncovered"]
    _closed_issue(cli_env, "Issue-1", _recent(1))
    rc, out, _ = _run(["check", "--devdoc", str(cli_env), "--project", "p"], capsys)
    assert out.splitlines() == ["host=h", "archive=", "scan=yes"]
    p = put_review(cli_env, "h", "2026-12-01.md", status="open")
    rc, out, err = _run(["check", "--devdoc", str(cli_env), "--project", "p"], capsys)
    assert rc == 1
    assert f"an open review of this host exists: {p}" in err
    assert "/devagent:efficiency p --close" in err


def _fig_line(issue, project="p"):
    o = json.loads((FIX / "figures.jsonl").read_text(encoding="utf-8").splitlines()[0])
    return json.dumps(dict(o, issue=issue, project=project))


def test_cli_write(cli_env, capsys, tmp_path):
    _closed_issue(cli_env, "Issue-1", _recent(1))
    _closed_issue(cli_env, "Issue-2", _recent(2))
    _closed_issue(cli_env, "Issue-3", _recent(3))
    figs = tmp_path / "f.jsonl"
    figs.write_text(_fig_line("Issue-1") + "\n" + _fig_line("Issue-2") + "\n", encoding="utf-8")
    rc, out, err = _run(["write", "--devdoc", str(cli_env), "--project", "p", "--last", "1", "--figures",
                         str(figs)], capsys)
    assert rc == 0, err
    lines = out.splitlines()
    assert lines[0] == ("efficiency: p: 1 issue(s) in the window: Issue-1; 1 not measured on this host; "
                        "1 waiting past --last")
    assert lines[1] == "project: p"
    path = Path(lines[2].removeprefix("wrote: "))
    assert path.parent == cli_env / "EfficiencyReviews" / "h"
    text = path.read_text(encoding="utf-8")
    assert eff.parse_header(text, "h").issues == ("Issue-1",)
    assert "Not measured on this host: Issue-3" in text.split("\n")


def test_cli_write_none_measured(cli_env, capsys, tmp_path):
    _closed_issue(cli_env, "Issue-1", _recent(1))
    figs = tmp_path / "f.jsonl"
    figs.write_text(_fig_line("Issue-7") + "\n", encoding="utf-8")
    rc, out, _ = _run(["write", "--devdoc", str(cli_env), "--project", "p", "--last", "10", "--figures",
                       str(figs)], capsys)
    assert rc == 0
    assert out.strip() == ("efficiency: p: no review written - none of the 1 uncovered closed issue(s) has "
                           "figures on this host (not measured: Issue-1)")
    assert not (cli_env / "EfficiencyReviews").exists()


def test_cli_write_no_calls(cli_env, capsys, tmp_path):
    _closed_issue(cli_env, "Issue-1", _recent(1))
    figs = tmp_path / "unread.jsonl"
    figs.write_text("[1]\n", encoding="utf-8")   # --no-calls: cost-report's output is not read
    rc, out, _ = _run(["write", "--devdoc", str(cli_env), "--project", "p", "--last", "10", "--figures",
                       str(figs), "--no-calls"], capsys)
    assert rc == 0 and "not measured: Issue-1" in out
    assert not (cli_env / "EfficiencyReviews").exists()


def test_cli_write_loses_the_one_open_race(cli_env, capsys, tmp_path, monkeypatch):
    _closed_issue(cli_env, "Issue-1", _recent(1))
    figs = tmp_path / "f.jsonl"
    figs.write_text(_fig_line("Issue-1") + "\n", encoding="utf-8")
    real = eff.create_exclusive
    theirs = {}

    def racing(folder, date, text, before=None):
        theirs["p"] = put_review(cli_env, "h", f"{date}.md", status="open")   # another run got there first
        return real(folder, date, text, before)

    monkeypatch.setattr(eff, "create_exclusive", racing)
    rc, out, err = _run(["write", "--devdoc", str(cli_env), "--project", "p", "--last", "10", "--figures",
                         str(figs)], capsys)
    assert rc == 1
    assert f"an open review of this host exists: {theirs['p']}" in err
    assert sorted(f.name for f in theirs["p"].parent.iterdir()) == [theirs["p"].name]


def test_cli_write_refusal_after_create_removes_its_file(cli_env, capsys, tmp_path, monkeypatch):
    _closed_issue(cli_env, "Issue-1", _recent(1))
    figs = tmp_path / "f.jsonl"
    figs.write_text(_fig_line("Issue-1") + "\n", encoding="utf-8")
    calls = []
    real = eff.reviews

    def failing_second(devdoc, host):
        calls.append(1)
        if len(calls) == 2:
            raise eff.Refusal("efficiency: injected")
        return real(devdoc, host)

    monkeypatch.setattr(eff, "reviews", failing_second)
    rc, _, err = _run(["write", "--devdoc", str(cli_env), "--project", "p", "--last", "10", "--figures",
                       str(figs)], capsys)
    assert rc == 1 and "injected" in err
    assert list((cli_env / "EfficiencyReviews" / "h").iterdir()) == []


# ---- #1169: --due ------------------------------------------------------------

def _log(devdoc: Path, issue: str, *entries):
    """A checklist whose ## Log holds (step, when) entries, written as tests/efficiency.bats' _closed does."""
    d = devdoc / issue
    d.mkdir(exist_ok=True)
    lines = "".join(f"- {when:%Y-%m-%d %H:%M}  {step}: x\n" for step, when in entries)
    (d / "checklist.md").write_text(f"# {issue}\n\n## Log\n{lines}", encoding="utf-8")


def _ago(days):
    return NOW - timedelta(days=days)


def test_due_every_default_is_10_when_absent():
    assert eff.due_every({}) == 10
    assert eff.due_every(None) == 10


@pytest.mark.parametrize("v,want", [(0, 0), (3, 3), ("3", 3), (999999999, 999999999), ("999999999", 999999999)])
def test_due_every_accepts(v, want):
    assert eff.due_every({"efficiency_review_every": v}) == want


@pytest.mark.parametrize("v", ["x", True, False, -1, 1000000000, "01", "", 3.0, " 3"])
def test_due_every_refuses(v):
    with pytest.raises(eff.Refusal) as e:
        eff.due_every({"efficiency_review_every": v})
    assert "efficiency_review_every must be a whole number" in str(e.value)


def test_due_every_names_the_value():
    with pytest.raises(eff.Refusal) as e:
        eff.due_every({"efficiency_review_every": "x"})
    assert str(e.value).endswith('(a quoted one too), not "x"')


def test_due_line_one_issue_one_day():
    assert eff.due_line("p", 1, 1) == ("efficiency review due for p: 1 issue(s) closed on this host are not yet "
                                       "reviewed, the oldest 1 day(s) ago; run /devagent:efficiency p")


def test_due_line_last_only_above_ten():
    assert eff.due_line("p", 10, 0).endswith("run /devagent:efficiency p")
    assert eff.due_line("p", 11, 0).endswith("run /devagent:efficiency p --last 11")
    assert "the oldest 0 day(s) ago" in eff.due_line("p", 1, -1)        # clock skew reads 0


def test_due_classify_live_and_stale(tmp_path):
    _log(tmp_path, "Issue-1", ("cleanup", _ago(2)))
    _log(tmp_path, "Issue-2", ("cleanup", _ago(31)))
    _log(tmp_path, "Issue-3", ("cleanup", _ago(3)), ("cleanup_open", _ago(2)))
    _log(tmp_path, "Issue-5", ("cleanup", _ago(25)), ("cleanup_open", _ago(24)), ("cleanup", _ago(2)))
    ids = ["Issue-1", "Issue-2", "Issue-3", "Issue-4", "Issue-5"]
    live, stale = eff.due_classify(tmp_path, ids, NOW)
    assert live == {"Issue-1": _ago(2).replace(second=0, microsecond=0),
                    "Issue-5": _ago(2).replace(second=0, microsecond=0)}
    assert stale == ["Issue-2", "Issue-3", "Issue-4"]                   # 31 days, reopened, no dir


def test_due_entries_true_keys_only():
    t = {"Issue-2": True, "Issue-1": True, "Issue-3": "x", "Issue-4": False, "notes": True}
    assert eff.due_entries({eff.DUE_TABLE: t}) == ["Issue-1", "Issue-2"]
    assert eff.due_entries({}) == []
    with pytest.raises(eff.Refusal):
        eff.due_entries({eff.DUE_TABLE: "x"})


def test_due_junk_keys():
    t = {"Issue-1": True, "Issue-3": "x", "notes": True, "a.b": True, "--set": True}
    assert eff.due_junk({eff.DUE_TABLE: t}) == ["Issue-3", "notes"]
    assert eff.due_junk({}) == []


def _state_file(tmp_path, text):
    f = tmp_path / "p.toml"
    f.write_text(text, encoding="utf-8")
    return f


def test_due_record_sets_and_unsets(tmp_path):
    f = _state_file(tmp_path, 'active_issue = ""\n\n[efficiency_closed_here]\nIssue-3 = true\n')
    assert eff.due_record(f, "Issue-1", ["Issue-3"]) is None
    assert eff.TOML._load(f)[eff.DUE_TABLE] == {"Issue-1": True}


def test_due_record_refuses_commented_state_byte_identical(tmp_path, capsys):
    f = _state_file(tmp_path, '# note\nactive_issue = ""\n')
    before = f.read_bytes()
    reason = eff.due_record(f, "Issue-1", [])
    assert "holds a comment" in reason
    assert f.read_bytes() == before
    assert "refusing to mutate comment-bearing file" in capsys.readouterr().err


def test_due_record_missing_state_writes_nothing(tmp_path):
    f = tmp_path / "p.toml"
    assert eff.due_record(f, "Issue-1", []).startswith("no state file")
    assert sorted(p.name for p in tmp_path.iterdir()) == []


@pytest.fixture
def due_env(tmp_path, monkeypatch):
    """(config, state dir, devdoc, state file) of one project p, host h, no archive."""
    monkeypatch.setenv("DEVAGENT_HOST_ID", "h")
    home = tmp_path / "home"
    (home / "state").mkdir(parents=True)
    monkeypatch.setenv("DA_HOME", str(home))
    devdoc = tmp_path / "devdoc"
    devdoc.mkdir()
    cfg = home / "config.toml"
    cfg.write_text(f'[project.p]\ndevdoc_dir = "{devdoc.as_posix()}"\nefficiency_review_every = 1\n', encoding="utf-8")
    state = home / "state" / "p.toml"
    state.write_text('active_issue = ""\n', encoding="utf-8")
    return cfg, home / "state", devdoc, state


def _due(env, issue, capsys, scope="all"):
    cfg, sd, _devdoc, _state = env
    rc = eff.main(["due", "--config", str(cfg), "--state-dir", str(sd), "--project", "p", "--issue", issue,
                   "--scope", scope], NOW)
    out = capsys.readouterr()
    return rc, out.out, out.err


def _listed(state):
    return eff.TOML._load(state).get(eff.DUE_TABLE, {})


def test_cmd_due_records_and_prints(due_env, capsys):
    _log(due_env[2], "Issue-1", ("cleanup", _ago(1)))
    rc, out, err = _due(due_env, "Issue-1", capsys)
    assert (rc, err) == (0, "")
    assert out == eff.due_line("p", 1, 1) + "\n"
    assert _listed(due_env[3]) == {"Issue-1": True}


def test_cmd_due_records_despite_a_bad_checklist_on_the_list(due_env, capsys):
    _cfg, _sd, devdoc, state = due_env
    state.write_text('active_issue = ""\n\n[efficiency_closed_here]\nIssue-9 = true\n', encoding="utf-8")
    (devdoc / "Issue-9").mkdir()
    (devdoc / "Issue-9" / "checklist.md").write_bytes(b"## Log\n- \xff\xfe\n")
    _log(devdoc, "Issue-1", ("cleanup", _ago(1)))
    rc, _out, err = _due(due_env, "Issue-1", capsys)
    assert rc == 0
    assert "efficiency: --due: p: stale entries not pruned:" in err
    assert _listed(state) == {"Issue-9": True, "Issue-1": True}


def test_cmd_due_unparseable_own_state_warns_and_returns_1(due_env, capsys):
    state = due_env[3]
    state.write_text("active_issue = \n", encoding="utf-8")
    before = state.read_bytes()
    rc, out, err = _due(due_env, "Issue-1", capsys)
    assert rc == 1 and out == ""
    assert "efficiency: --due: p: stale entries not pruned:" in err
    assert "efficiency: --due: Issue-1 not recorded for p: _toml transact exit 2" in err
    assert "efficiency: --due: p not counted:" in err
    assert state.read_bytes() == before


def test_cmd_due_non_table_own_list_warns_and_returns_1(due_env, capsys):
    state = due_env[3]
    state.write_text('active_issue = ""\nefficiency_closed_here = "x"\n', encoding="utf-8")
    rc, _out, err = _due(due_env, "Issue-1", capsys)
    assert rc == 1
    assert "[efficiency_closed_here] is not a table" in err
    assert "Issue-1 not recorded for p" in err


def test_cmd_due_missing_own_state_records_nothing(due_env, capsys):
    state = due_env[3]
    state.unlink()
    rc, out, err = _due(due_env, "Issue-1", capsys)
    assert (rc, out) == (1, "")
    assert f"efficiency: --due: Issue-1 not recorded for p: no state file {state}" in err
    assert not state.exists() and not state.with_name("p.toml.lock").exists()


def test_cmd_due_non_issue_id_neither_recorded_nor_counted(due_env, capsys):
    _log(due_env[2], "Foo-1", ("cleanup", _ago(1)))
    rc, out, err = _due(due_env, "Foo-1", capsys)
    assert (rc, out) == (0, "")
    assert "Foo-1 not recorded for p: no review can cover an id that is not Issue-N or Issue-Fork-N" in err
    assert _listed(due_env[3]) == {}


def test_cmd_due_bad_id_exits_2(due_env, capsys):
    rc, _out, err = _due(due_env, "Issue-1.x", capsys)
    assert rc == 2
    assert "--due needs an issue id of letters, digits, _ and -: 'Issue-1.x'" in err


def test_cmd_due_prunes_junk_and_stale_keys(due_env, capsys):
    _cfg, _sd, devdoc, state = due_env
    state.write_text('active_issue = ""\n\n[efficiency_closed_here]\nIssue-3 = "x"\nnotes = true\n'
                     'Issue-4 = true\nIssue-5 = true\n', encoding="utf-8")
    _log(devdoc, "Issue-4", ("cleanup", _ago(40)))
    _log(devdoc, "Issue-5", ("cleanup", _ago(2)))
    _log(devdoc, "Issue-1", ("cleanup", _ago(1)))
    rc, out, _err = _due(due_env, "Issue-1", capsys)
    assert rc == 0
    assert _listed(state) == {"Issue-5": True, "Issue-1": True}
    assert out == eff.due_line("p", 2, 2) + "\n"
