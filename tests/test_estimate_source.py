"""Tests for scripts/lib/estimate-source.py (#937): one keyed estimate source
reader that walks the plan's line, then the WBS leaf, then the newest
on-scale estimates file, and never answers zero."""
import ast
import importlib.util
import json
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
LIB = REPO / "scripts" / "lib" / "estimate-source.py"
SH = REPO / "scripts" / "estimate-source.sh"
FIX = REPO / "tests" / "fixtures" / "estimate-source"
ISSUE = "Issue-937"


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


es = _load("estimate_source", LIB)


def _tree(tmp_path, plan=None, wbs=None, estimates=None, issue=ISSUE):
    """A devdoc under tmp_path: (issue_dir, devdoc). `estimates` maps the
    file name to write to the fixture to copy."""
    devdoc = tmp_path / "devdoc"
    issue_dir = devdoc / issue
    issue_dir.mkdir(parents=True)
    if plan is not None:
        shutil.copyfile(FIX / plan, issue_dir / "imPlan.md")
    if wbs is not None:
        shutil.copyfile(FIX / wbs, devdoc / "WBS.md")
    for name, fixture in (estimates or {}).items():
        shutil.copyfile(FIX / fixture, devdoc / name)
    return issue_dir, devdoc


def _read(tmp_path, key="est", issue=ISSUE, **kw):
    issue_dir, devdoc = _tree(tmp_path, issue=issue, **kw)
    return es.read_source(issue_dir, devdoc, issue, key)


def _got(r):
    return (r["status"], r["source"], r["class"], r["mid"])


def test_result_keys(tmp_path):
    r = _read(tmp_path, plan="plan-est.md")
    assert set(r) == {"schema", "key", "status", "source", "path", "line", "class",
                      "raw", "low", "high", "mid"}
    assert (r["schema"], r["key"]) == (1, "est")


def test_plan_value_first(tmp_path):
    r = _read(tmp_path, plan="plan-est.md", wbs="wbs-9h.md")
    assert _got(r) == ("value", "plan", "time", 5)
    assert (r["raw"], r["low"], r["high"]) == ("4-6h", 4, 6)
    assert r["line"] == 7
    assert r["path"].endswith("imPlan.md")


def test_missing_key_falls_through_to_wbs(tmp_path):
    r = _read(tmp_path, plan="plan-no-est.md", wbs="wbs-leaf.md")
    assert _got(r) == ("value", "wbs", "time", 7)
    assert r["raw"] == "5.5-8.5h"
    assert r["path"].endswith("WBS.md")


def test_no_plan_falls_through_to_wbs(tmp_path):
    assert _got(_read(tmp_path, wbs="wbs-leaf.md")) == ("value", "wbs", "time", 7)


def test_falls_through_to_estimates_file(tmp_path):
    r = _read(tmp_path, plan="plan-no-est.md", wbs="wbs-no-est.md",
              estimates={"estimates-2026-12-02-x.md": "estimates-new.md"})
    assert _got(r) == ("value", "estimates", "time", 7)
    assert r["raw"] == "5.5-8.5h"
    assert r["path"].endswith("estimates-2026-12-02-x.md")
    assert r["line"] == 8


def test_unreadable_newest_estimates_file_stops_the_walk(tmp_path):
    issue_dir, devdoc = _tree(tmp_path, estimates={"estimates-2026-12-02-old.md": "estimates-new.md"})
    (devdoc / "estimates-2026-12-10-new.md").mkdir()
    r = es.read_source(issue_dir, devdoc, ISSUE, "est")
    assert _got(r) == ("unevaluated", "estimates", "unreadable", None)
    assert r["path"].endswith("estimates-2026-12-10-new.md")


def test_non_utf8_estimates_file_is_unreadable(tmp_path):
    issue_dir, devdoc = _tree(tmp_path, estimates={"estimates-2026-12-02-old.md": "estimates-new.md"})
    (devdoc / "estimates-2026-12-10-new.md").write_bytes(
        b"| # | hours |\n|---|---|\n| #937 | 3\xff |\n")
    r = es.read_source(issue_dir, devdoc, ISSUE, "est")
    assert _got(r) == ("unevaluated", "estimates", "unreadable", None)


def test_scale_boundary_date(tmp_path):
    r = _read(tmp_path / "a", estimates={"estimates-2026-11-08-x.md": "estimates-new.md"})
    assert _got(r) == ("unevaluated", None, "absent", None)
    r = _read(tmp_path / "b", estimates={"estimates-2026-11-09-x.md": "estimates-new.md"})
    assert _got(r) == ("value", "estimates", "time", 7)
    assert es.ESTIMATES_SCALE_FROM == "2026-11-09"


def test_newest_file_with_row_wins(tmp_path):
    r = _read(tmp_path / "a", estimates={"estimates-2026-11-13-r.md": "estimates-old.md",
                                         "estimates-2026-12-02-r.md": "estimates-new.md"})
    assert (r["source"], r["mid"]) == ("estimates", 7)
    r = _read(tmp_path / "b", estimates={"estimates-2026-11-13-r.md": "estimates-old.md",
                                         "estimates-2026-12-02-r.md": "estimates-no-row.md"})
    assert (r["source"], r["mid"], r["raw"]) == ("estimates", 3.5, "3-4h")


def test_empty_cell_falls_through_to_older_file(tmp_path):
    r = _read(tmp_path, estimates={"estimates-2026-11-13-r.md": "estimates-old.md",
                                   "estimates-2026-12-02-r.md": "estimates-empty-cell.md"})
    assert (r["source"], r["raw"]) == ("estimates", "3-4h")


def test_first_row_wins_and_table_scope(tmp_path):
    r = _read(tmp_path, estimates={"estimates-2026-12-02-r.md": "estimates-first-row.md"})
    assert (r["source"], r["raw"], r["mid"]) == ("estimates", "2-3h", 2.5)


def test_wbs_placeholder_unevaluated(tmp_path):
    r = _read(tmp_path, wbs="wbs-placeholder.md",
              estimates={"estimates-2026-12-02-x.md": "estimates-new.md"})
    assert _got(r) == ("unevaluated", "wbs", "placeholder", None)
    assert r["raw"] == "?w"


def test_plan_placeholder_does_not_fall_through(tmp_path):
    r = _read(tmp_path, plan="plan-placeholder.md", wbs="wbs-leaf.md")
    assert _got(r) == ("unevaluated", "plan", "placeholder", None)


def test_unreadable_wbs_is_unevaluated(tmp_path):
    r = _read(tmp_path, wbs="wbs-bad-utf8.md",
              estimates={"estimates-2026-12-02-x.md": "estimates-new.md"})
    assert _got(r) == ("unevaluated", "wbs", "unreadable", None)


def test_conflicting_leaves_unevaluated(tmp_path):
    r = _read(tmp_path, wbs="wbs-conflict.md")
    assert _got(r) == ("unevaluated", "wbs", "unreadable", None)


def test_tok_never_reads_estimates_file(tmp_path):
    r = _read(tmp_path, key="tok", estimates={"estimates-2026-12-02-x.md": "estimates-new.md"})
    assert _got(r) == ("unevaluated", None, "absent", None)
    r = _read(tmp_path / "w", key="tok", wbs="wbs-leaf.md")
    assert (r["status"], r["source"], r["class"], r["low"], r["high"], r["mid"]) == (
        "value", "wbs", "tokens", 20000000, 30000000, 25000000)


def test_decimal_midpoints(tmp_path):
    assert _read(tmp_path / "a", wbs="wbs-decimal.md")["mid"] == 5.25
    assert _read(tmp_path / "b", wbs="wbs-days.md")["mid"] == 3.2


def test_block_problem_unevaluated(tmp_path):
    r = _read(tmp_path, plan="plan-block-problem.md", wbs="wbs-leaf.md")
    assert _got(r) == ("unevaluated", "plan", "block-problem", None)
    assert r["line"] == 7


def test_unreadable_plan_line_unevaluated(tmp_path):
    r = _read(tmp_path, plan="plan-unreadable.md", wbs="wbs-leaf.md")
    assert _got(r) == ("unevaluated", "plan", "unreadable", None)


def test_oserror_plan_unreadable(tmp_path):
    issue_dir, devdoc = _tree(tmp_path, wbs="wbs-leaf.md")
    (issue_dir / "imPlan.md").mkdir()
    r = es.read_source(issue_dir, devdoc, ISSUE, "est")
    assert _got(r) == ("unevaluated", "plan", "unreadable", None)


def test_non_issue_id_skips_estimates(tmp_path):
    r = _read(tmp_path, issue="Issue-Fork-165",
              estimates={"estimates-2026-12-02-x.md": "estimates-new.md"})
    assert _got(r) == ("unevaluated", None, "unsupported-id", None)


def test_bad_key_raises(tmp_path):
    issue_dir, devdoc = _tree(tmp_path)
    with pytest.raises(ValueError):
        es.read_source(issue_dir, devdoc, ISSUE, "foo")


UNEVALUATED = (
    dict(plan="plan-placeholder.md"), dict(plan="plan-block-problem.md"),
    dict(plan="plan-unreadable.md"), dict(wbs="wbs-placeholder.md"),
    dict(wbs="wbs-bad-utf8.md"), dict(wbs="wbs-conflict.md"), dict(),
    dict(estimates={"estimates-2026-11-08-x.md": "estimates-new.md"}),
)


def test_never_zero(tmp_path):
    for i, kw in enumerate(UNEVALUATED):
        r = _read(tmp_path / str(i), **kw)
        assert r["status"] == "unevaluated", kw
        assert (r["low"], r["high"], r["mid"]) == (None, None, None), kw


def _py(*args):
    return subprocess.run([sys.executable, str(LIB), *map(str, args)],
                          capture_output=True, text=True, check=False)


def test_cli_exit_codes(tmp_path):
    issue_dir, devdoc = _tree(tmp_path, plan="plan-est.md")
    p = _py("--issue-dir", issue_dir, "est")
    assert (p.returncode, p.stderr) == (0, "")
    assert p.stdout.count("\n") == 1
    assert json.loads(p.stdout)["source"] == "plan"
    p = _py("--issue-dir", issue_dir, "tok")
    assert p.returncode == 0
    p = _py("--issue-dir", issue_dir.parent / "Issue-1", "est")
    assert (p.returncode, p.stdout) == (2, "")
    p = _py("--issue-dir", issue_dir, "foo")
    assert (p.returncode, p.stdout) == (2, "")
    (tmp_path / "devdoc" / "Issue-2").mkdir()
    p = _py("--issue-dir", tmp_path / "devdoc" / "Issue-2", "est")
    assert p.returncode == 1
    assert p.stdout.count("\n") == 1
    assert json.loads(p.stdout)["status"] == "unevaluated"


def test_source_parses_at_python_3_8():
    ast.parse(LIB.read_text(encoding="utf-8"), feature_version=(3, 8))
