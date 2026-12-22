"""Tests for scripts/lib/scope-rules.py (#1318): the split thresholds' layers and
grammar, and the R1/R2/T1 decision over the plan's checked size line."""
import ast
import importlib.util
import subprocess
import sys
from decimal import Decimal
from pathlib import Path

import pytest

LIB = Path(__file__).resolve().parent.parent / "scripts" / "lib" / "scope-rules.py"
R1, R2, T1 = "split_r1_prod_lines", "split_r2_code_lines", "split_t1_hours"


def _load():
    spec = importlib.util.spec_from_file_location("scope_rules", LIB)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


sr = _load()


def _issue(tmp_path, prod="200", tests="300", docs="0", other="0", est="3h", line=None):
    issue_dir = tmp_path / "devdoc" / "Issue-1"
    issue_dir.mkdir(parents=True, exist_ok=True)
    if line is None:
        line = (f"- Estimate (scope): {{est: {est}, tok: ?, prod: {prod}, "
                f"tests: {tests}, docs: {docs}, other: {other}}}")
    (issue_dir / "imPlan.md").write_text(
        f"# Issue-1\n\n### Size estimate\n- prose\n{line}\n", encoding="utf-8")
    return issue_dir


def _cfg(project=None, defaults=None):
    cfg = {}
    if defaults is not None:
        cfg["defaults"] = defaults
    if project is not None:
        cfg["project"] = {"toy": project}
    return cfg


def _decide(issue_dir, project=None, defaults=None, waived=None):
    return sr.decide(issue_dir, sr.resolve(_cfg(project, defaults), "toy"), waived or {})


def _line(lines, prefix):
    hits = [x for x in lines if x.startswith(prefix)]
    assert len(hits) == 1, (prefix, lines)
    return hits[0]


def _run(*argv):
    return subprocess.run([sys.executable, str(LIB), *map(str, argv)],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          encoding="utf-8")


def _toml(tmp_path, text):
    path = tmp_path / "config.toml"
    path.write_text(text, encoding="utf-8")
    return path


# ---- resolve ---------------------------------------------------------------

def test_shipped_defaults():
    values, faults, warnings = sr.resolve({}, "toy")
    assert values == {R1: (Decimal(1000), "shipped"), R2: (Decimal(1500), "shipped"),
                      T1: (Decimal(7), "shipped")}
    assert (faults, warnings) == ([], [])


def test_project_wins_over_defaults():
    values, _f, _w = sr.resolve(_cfg({R1: 1300}, {R1: 1200, R2: 1600}), "toy")
    assert values[R1] == (Decimal(1300), "[project.toy]")
    assert values[R2] == (Decimal(1600), "[defaults]")


@pytest.mark.parametrize("value", [1300, "1300", 1000.0, 7.25, "0.5", 9999999])
def test_accepted_shapes(value):
    values, faults, _w = sr.resolve(_cfg({R1: value}), "toy")
    assert faults == []
    assert values[R1] == (Decimal(str(value)), "[project.toy]")


MALFORMED = [
    ("abc", '"abc"'), (0, "0"), (-5, "-5"), ("", '""'), (True, "true"),
    ({"a": 1}, '{"a": 1}'), ([1], "[1]"), (float("nan"), "NaN"),
    (float("inf"), "Infinity"), ("１０００", '"\\uff11\\uff10\\uff10\\uff10"'),
    ("12345678", '"12345678"'), (10000000, "10000000"), (1e-300, "1e-300"),
    (1e-21, "1e-21"), ("0." + "1" * 21, '"0.111111111111111111111"'),
]


@pytest.mark.parametrize("value,shown", MALFORMED)
def test_malformed_r1_is_a_fault(tmp_path, value, shown):
    # One grammar for every key: R2's fault and T1's warning have a case each below.
    code, lines = _decide(_issue(tmp_path), {R1: value})
    assert code == 6
    assert lines == [f"threshold: {R1} in [project.toy] is malformed: {shown}",
                     f"reason: scope: malformed threshold {R1}"]


def test_both_malformed_are_named_in_one_reason(tmp_path):
    code, lines = _decide(_issue(tmp_path), {R1: 0}, {R2: "x"})
    assert code == 6
    assert lines == [f"threshold: {R1} in [project.toy] is malformed: 0",
                     f'threshold: {R2} in [defaults] is malformed: "x"',
                     f"reason: scope: malformed threshold {R1}, {R2}"]


def test_a_long_malformed_value_is_cut_at_40_characters(tmp_path):
    _code, lines = _decide(_issue(tmp_path), {R1: "x" * 500})
    assert lines[0].endswith('is malformed: "' + "x" * 39)


def test_malformed_project_r1_never_falls_to_a_valid_default(tmp_path):
    assert _decide(_issue(tmp_path), {R1: "abc"}, {R1: 1200})[0] == 6


def test_malformed_default_under_a_valid_override_does_not_hold(tmp_path):
    assert _decide(_issue(tmp_path), {R1: 1200}, {R1: "abc"})[0] == 0


def test_malformed_t1_warns_and_uses_the_next_layer(tmp_path):
    code, lines = _decide(_issue(tmp_path), {T1: "abc"}, {T1: 9})
    assert code == 0
    assert _line(lines, "warning: ") == (
        f"warning: {T1} in [project.toy] is malformed: \"abc\"; using 9 ([defaults])")
    assert _line(lines, "T1: ") == "T1: clear, hours 3 <= 9"


def test_malformed_t1_in_defaults_uses_the_shipped_value(tmp_path):
    _code, lines = _decide(_issue(tmp_path), None, {T1: "x"})
    assert _line(lines, "warning: ").endswith('"x"; using 7 (shipped)')


# ---- decide ----------------------------------------------------------------

def test_docs_and_other_change_no_outcome(tmp_path):
    code, lines = _decide(_issue(tmp_path, "200", "300", "5000", "9000"))
    assert code == 0
    assert lines == [
        "thresholds: R1=1000 (shipped) R2=1500 (shipped) T1=7 (shipped)",
        "R1: clear, production 200 <= 1000",
        "R2: clear, production+tests 500 < 1500",
        "T1: clear, hours 3 <= 7",
        "flags: none",
        "log: size=prod:200 tests:300 docs:5000 other:9000 hours:3, flags=none",
    ]


def test_r1_boundary(tmp_path):
    assert _decide(_issue(tmp_path, "1000", "0"))[0] == 0
    code, lines = _decide(_issue(tmp_path, "1000-1001", "0"))
    assert code == 5
    assert _line(lines, "R1: ") == "R1: fired, production 1000.5 > 1000"
    assert _line(lines, "reason: ") == "reason: scope: R1 fired, production 1000.5 > 1000"
    assert not [x for x in lines if x.startswith("log: ")]


def test_r2_boundary(tmp_path):
    assert _decide(_issue(tmp_path, "900", "599"))[0] == 0
    code, lines = _decide(_issue(tmp_path, "900", "600"))
    assert code == 5
    assert _line(lines, "reason: ") == "reason: scope: R2 fired, production+tests 1500 >= 1500"


def test_t1_alone_flags(tmp_path):
    assert _line(_decide(_issue(tmp_path, est="7h"))[1], "flags: ") == "flags: none"
    code, lines = _decide(_issue(tmp_path, est="7.5h"))
    assert code == 0
    assert _line(lines, "T1: ") == "T1: flagged, hours 7.5 > 7: split candidate"
    assert _line(lines, "log: ").endswith("hours:7.5, flags=T1")
    assert not [x for x in lines if x.startswith("reason: ")]


def test_waiver_is_per_rule(tmp_path):
    issue_dir = _issue(tmp_path, "1200", "600", est="8h")
    code, lines = _decide(issue_dir)
    assert (code, _line(lines, "reason: ")) == (
        5, "reason: scope: R1 fired, production 1200 > 1000; "
           "R2 fired, production+tests 1800 >= 1500")
    one = {"R1": "questions/01-scope.md"}
    code, lines = _decide(issue_dir, waived=one)
    assert code == 5
    assert _line(lines, "waived: ") == "waived: R1 (questions/01-scope.md)"
    assert _line(lines, "flags: ") == "flags: R1:waived,T1"
    assert _line(lines, "reason: ") == "reason: scope: R2 fired, production+tests 1800 >= 1500"
    code, lines = _decide(issue_dir, waived=dict(one, R2="questions/03-scope.md"))
    assert code == 0
    assert _line(lines, "log: ").endswith("flags=R1:waived,R2:waived,T1")


def test_a_waiver_of_a_rule_that_did_not_fire_is_not_listed(tmp_path):
    code, lines = _decide(_issue(tmp_path), waived={"R1": "questions/01-scope.md"})
    assert (code, _line(lines, "flags: ")) == (0, "flags: none")
    assert not [x for x in lines if x.startswith("waived: ")]


@pytest.mark.parametrize("low", ["0." + "1" * 20, 1.234567890123456e-05])
def test_reason_is_one_line_within_200_bytes(tmp_path, low):
    code, lines = _decide(_issue(tmp_path, "9999998-9999999", "9999998-9999999"),
                          {R1: low, R2: low})
    reason = _line(lines, "reason: ")[len("reason: "):]
    assert code == 5
    assert "R1 fired" in reason and "R2 fired" in reason
    assert len(reason.encode("utf-8")) <= 200


@pytest.mark.parametrize("line,shown", [
    ("no estimate", "size absent: no structured estimate"),
    ("- Estimate (confirmed): {est: 3h, tok: ?}",
     "size incomplete: no prod value; no tests value; no docs value; no other value"),
])
def test_size_line_absent_or_incomplete_exits_3(tmp_path, line, shown):
    # The size line is checked before the thresholds: 3 wins over 6.
    assert _decide(_issue(tmp_path, line=line), {R1: "abc"}) == (3, [shown])


# ---- the CLI ---------------------------------------------------------------

def test_decide_cli(tmp_path):
    cfg = _toml(tmp_path, f"[project.toy]\n{R1} = 1100\n")
    issue_dir = _issue(tmp_path, "1200", "0")
    base = ["decide", "--config", cfg, "--project", "toy", "--issue-dir", issue_dir]
    r = _run(*base)
    assert (r.returncode, r.stderr) == (5, "")
    assert "R1: fired, production 1200 > 1100\n" in r.stdout
    r = _run(*base, "--waived", "R1=questions/01-scope.md")
    assert r.returncode == 0
    assert "waived: R1 (questions/01-scope.md)\n" in r.stdout
    assert _run(*base, "--waived", "T1=x").returncode == 2


def test_unreadable_config_or_plan_exits_1(tmp_path):
    issue_dir = _issue(tmp_path)
    good, tail = _toml(tmp_path, ""), ["--project", "toy", "--issue-dir"]
    bad = tmp_path / "bad.toml"
    empty = tmp_path / "devdoc" / "Issue-2"
    empty.mkdir()
    for text in ("not toml [", "defaults = 3\n", "[project]\ntoy = 3\n"):
        bad.write_text(text, encoding="utf-8")
        r = _run("decide", "--config", bad, *tail, issue_dir)
        assert (r.returncode, r.stdout) == (1, "")
        assert r.stderr.startswith("scope-rules: cannot read the config")
        assert len(r.stderr.splitlines()) == 1
    r = _run("decide", "--config", good, *tail, empty)
    assert (r.returncode, r.stdout) == (1, "")
    assert r.stderr.startswith("scope-rules: cannot read the plan ")


def test_a_crash_exits_4(tmp_path):
    lone = tmp_path / LIB.name  # without the modules it imports
    lone.write_bytes(LIB.read_bytes())
    r = subprocess.run([sys.executable, str(lone), "thresholds", "--config", "x"],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, encoding="utf-8")
    assert (r.returncode, r.stdout) == (4, "")
    assert r.stderr.startswith("scope-rules: internal error: ")


RULE = "must be a number above 0 and at most 9999999, with at most 20 decimal places"


def test_thresholds_cli(tmp_path):
    cfg = _toml(tmp_path, f'[defaults]\n{T1} = "x"\n[project.toy]\n{R1} = 1300\n'
                          f'{R2} = 0\nsplit_r2_code_line = 5\n[project.bare]\n')
    r = _run("thresholds", "--config", cfg, "--project", "toy")
    assert (r.returncode, r.stdout) == (
        3, f"ok\tproject.toy.{R1}\nfail\tproject.toy.{R2}\t{RULE}, got 0\n"
           "fail\tproject.toy.split_r2_code_line\tunknown key; the split thresholds are "
           f"{R1}, {R2} and {T1}\n")
    r = _run("thresholds", "--config", cfg)
    assert (r.returncode, r.stdout) == (3, f'fail\tdefaults.{T1}\t{RULE}, got "x"\n')
    r = _run("thresholds", "--config", cfg, "--project", "bare")
    assert (r.returncode, r.stdout) == (0, "")


def test_syntax_is_python_3_8():
    ast.parse(LIB.read_text(encoding="utf-8"), feature_version=(3, 8))
