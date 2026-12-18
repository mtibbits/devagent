"""Tests for scripts/lib/size-bins.py (#937): the first-match line-bin
classifier, its override file `<devdoc>/size-bins.toml`, and per-file totals."""
import ast
import importlib.util
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
LIB = REPO / "scripts" / "lib" / "size-bins.py"
FIX = REPO / "tests" / "fixtures" / "size-bins"


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


sb = _load("size_bins", LIB)


def _devdoc(tmp_path, fixture=None, text=None):
    d = tmp_path / "devdoc"
    d.mkdir()
    if fixture is not None:
        shutil.copyfile(FIX / fixture, d / "size-bins.toml")
    if text is not None:
        (d / "size-bins.toml").write_text(text, encoding="utf-8")
    return d


def _cli(*args):
    return subprocess.run([sys.executable, str(LIB), *map(str, args)],
                          capture_output=True, text=True, check=False)


def _rules(devdoc):
    return sb.load_rules(devdoc)


def test_defaults(tmp_path):
    rules = _rules(_devdoc(tmp_path))
    assert sb.classify("tests/a.sh", rules) == ("tests", "default:tests/**")
    assert sb.classify("pkg/test_x.py", rules) == ("tests", "default:test_*")
    assert sb.classify("docs/a.txt", rules) == ("docs", "default:docs/**")
    assert sb.classify("README.md", rules) == ("docs", "default:*.md")
    assert sb.classify("uv.lock", rules) == ("other", "default:*.lock")
    assert sb.classify("src/a.py", rules) == ("production", "fallback")
    assert sb.classify("./tests/a.sh", rules) == ("tests", "default:tests/**")


def test_override_first_match(tmp_path):
    with_override = _rules(_devdoc(tmp_path, "devagent.toml"))
    assert sb.classify("commands/foo.md", with_override) == ("production", "override:0")
    assert sb.classify("evals/evals.json", with_override) == ("tests", "override:6")
    (tmp_path / "bare").mkdir()
    bare = _rules(tmp_path / "bare")
    assert sb.classify("commands/foo.md", bare) == ("docs", "default:*.md")
    assert sb.classify("docs-site/a.md", with_override) == ("docs", "default:*.md")
    assert sb.classify("docs-site/a.js", with_override) == ("production", "fallback")


def test_devagent_override_has_seven_entries(tmp_path):
    p = _cli("check", "--devdoc", _devdoc(tmp_path, "devagent.toml"))
    assert (p.returncode, p.stdout, p.stderr) == (0, "size-bins.toml ok: 7 entries\n", "")


def test_bins_missing_and_empty(tmp_path):
    d = _devdoc(tmp_path, "malformed-no-bins.toml")
    p = _cli("check", "--devdoc", d)
    assert p.returncode == 3
    assert p.stdout == f"size-bins.toml is malformed: {d / 'size-bins.toml'}: bins is missing\n"
    (tmp_path / "empty").mkdir()
    (tmp_path / "empty" / "size-bins.toml").write_text("bins = []\n", encoding="utf-8")
    p = _cli("check", "--devdoc", tmp_path / "empty")
    assert (p.returncode, p.stdout) == (0, "size-bins.toml ok: 0 entries\n")


def test_check_absent_is_silent(tmp_path):
    p = _cli("check", "--devdoc", _devdoc(tmp_path))
    assert (p.returncode, p.stdout, p.stderr) == (0, "", "")


def test_star_stops_at_slash():
    assert not sb.glob_regex("commands/*").fullmatch("commands/a/b.md")
    assert sb.glob_regex("commands/**").fullmatch("commands/a/b.md")
    assert sb.glob_regex("**/fixtures/**").fullmatch("tests/x/fixtures/a.md")
    assert sb.glob_regex("**/fixtures/**").fullmatch("fixtures/a.md")
    assert sb.glob_regex("a?c").fullmatch("abc")
    assert not sb.glob_regex("a?c").fullmatch("a/c")
    assert sb.glob_regex("a.b").fullmatch("a.b")
    assert not sb.glob_regex("a.b").fullmatch("axb")


MALFORMED = {
    "malformed-not-list.toml": "bins is not an array",
    "malformed-triple.toml": "bins[0] is not a [pattern, bin] pair",
    "malformed-bad-bin.toml": "bins[1]: bin 'prd' is not production, tests, docs or other",
    "malformed-empty-pattern.toml": ("bins[0]: pattern is empty, over 200 characters, "
                                     "absolute or has a control character"),
    "malformed-abs-pattern.toml": ("bins[0]: pattern is empty, over 200 characters, "
                                   "absolute or has a control character"),
    "malformed-extra-key.toml": "unknown key 'colour'",
    "malformed-too-many.toml": "more than 500 entries",
    "malformed-no-bins.toml": "bins is missing",
}


def test_malformed_override_each_shape(tmp_path):
    assert {p.name for p in FIX.glob("malformed-*.toml")} == set(MALFORMED) | {
        "malformed-toml-error.toml"}
    for name, detail in MALFORMED.items():
        d = tmp_path / name
        d.mkdir()
        shutil.copyfile(FIX / name, d / "size-bins.toml")
        p = _cli("check", "--devdoc", d)
        assert p.returncode == 3, name
        assert p.stdout == f"size-bins.toml is malformed: {d / 'size-bins.toml'}: {detail}\n", name
        assert p.stderr == "", name
    d = tmp_path / "toml-error"
    d.mkdir()
    shutil.copyfile(FIX / "malformed-toml-error.toml", d / "size-bins.toml")
    p = _cli("check", "--devdoc", d)
    assert p.returncode == 3
    assert p.stdout.startswith(
        f"size-bins.toml is malformed: {d / 'size-bins.toml'}: not valid TOML: ")
    assert p.stdout.count("\n") == 1


def test_malformed_names_are_cut_and_scrubbed(tmp_path):
    bad = "x" * 50
    d = _devdoc(tmp_path, text=f'bins = [["a", "{bad}"]]\n"k\\u0007ey" = 1\n')
    with pytest.raises(sb.Malformed) as e:
        sb.load_rules(d)
    assert e.value.detail == "unknown key 'k?ey'"
    (tmp_path / "b").mkdir()
    (tmp_path / "b" / "size-bins.toml").write_text(
        f'bins = [["a", "{bad}\\u0007"]]\n', encoding="utf-8")
    with pytest.raises(sb.Malformed) as e:
        sb.load_rules(tmp_path / "b")
    assert e.value.detail == (f"bins[0]: bin '{'x' * 40}' is not production, tests, "
                              "docs or other")


def test_control_character_pattern_and_bad_bytes(tmp_path):
    d = _devdoc(tmp_path, text='bins = [["a\\tb", "docs"]]\n')
    with pytest.raises(sb.Malformed) as e:
        sb.load_rules(d)
    assert e.value.detail.startswith("bins[0]: pattern is empty")
    (tmp_path / "u").mkdir()
    (tmp_path / "u" / "size-bins.toml").write_bytes(b'bins = [["\xff", "docs"]]\n')
    p = _cli("check", "--devdoc", tmp_path / "u")
    assert p.returncode == 3
    assert ": not valid TOML: " in p.stdout


def test_limits(tmp_path):
    def write(d, entries):
        d.mkdir()
        body = ", ".join(f'["{pat}", "docs"]' for pat in entries)
        (d / "size-bins.toml").write_text(f"bins = [{body}]\n", encoding="utf-8")
        return d
    ok = _cli("check", "--devdoc", write(tmp_path / "500", [f"p{i}" for i in range(500)]))
    assert (ok.returncode, ok.stdout) == (0, "size-bins.toml ok: 500 entries\n")
    over = _cli("check", "--devdoc", write(tmp_path / "501", [f"p{i}" for i in range(501)]))
    assert over.returncode == 3
    assert over.stdout.endswith(": more than 500 entries\n")
    ok = _cli("check", "--devdoc", write(tmp_path / "200", ["a" * 200]))
    assert (ok.returncode, ok.stdout) == (0, "size-bins.toml ok: 1 entries\n")
    over = _cli("check", "--devdoc", write(tmp_path / "201", ["a" * 201]))
    assert over.returncode == 3
    assert "bins[0]: pattern is empty, over 200 characters" in over.stdout


def test_total_sums_ranges(tmp_path):
    rules = _rules(_devdoc(tmp_path))
    listing = "# per-file estimate\n100 a.py\n\n50-80 b.py\n10 tests/t.sh\n"
    assert sb.total(listing, rules) == "prod: 150-180, tests: 10, docs: 0, other: 0"


def test_total_bad_line_names_its_number(tmp_path):
    rules = _rules(_devdoc(tmp_path))
    for bad in ("100", "1,200 a.py", "? a.py", "80-50 a.py", "x a.py"):
        with pytest.raises(sb.ListingError) as e:
            sb.total("10 a.py\n" + bad + "\n", rules)
        assert e.value.lineno == 2, bad


def test_total_refuses_an_absolute_path(tmp_path):
    rules = _rules(_devdoc(tmp_path, "devagent.toml"))
    with pytest.raises(sb.ListingError) as e:
        sb.total("10 commands/a.md\n20 /home/u/src/devAgent/skills/x/SKILL.md\n", rules)
    assert e.value.lineno == 2
    assert "absolute path" in str(e.value)


def test_unreadable_override_is_malformed_not_absent(tmp_path):
    dangling = tmp_path / "dangling"
    dangling.mkdir()
    (dangling / sb.OVERRIDE_NAME).symlink_to(tmp_path / "missing.toml")
    as_dir = tmp_path / "as-dir"
    (as_dir / sb.OVERRIDE_NAME).mkdir(parents=True)
    for devdoc in (dangling, as_dir):
        with pytest.raises(sb.Malformed) as e:
            sb.load_override(devdoc)
        assert "cannot be read" in str(e.value), devdoc


def test_cli_classify_and_total(tmp_path):
    d = _devdoc(tmp_path, "devagent.toml")
    p = _cli("classify", "--devdoc", d, "commands/foo.md", "src/a.py")
    assert (p.returncode, p.stderr) == (0, "")
    assert p.stdout == ("production\tcommands/foo.md\toverride:0\n"
                        "production\tsrc/a.py\tfallback\n")
    listing = tmp_path / "listing.txt"
    listing.write_text("100 a.py\n10 tests/t.sh\n", encoding="utf-8")
    p = _cli("total", "--devdoc", d, listing)
    assert (p.returncode, p.stdout, p.stderr) == (
        0, "prod: 100, tests: 10, docs: 0, other: 0\n", "")
    listing.write_text("100 a.py\nbad\n", encoding="utf-8")
    p = _cli("total", "--devdoc", d, listing)
    assert (p.returncode, p.stdout) == (2, "")
    assert "line 2" in p.stderr


def test_cli_refuses_malformed_for_classify_and_total(tmp_path):
    d = _devdoc(tmp_path, "malformed-bad-bin.toml")
    listing = tmp_path / "l.txt"
    listing.write_text("1 a.py\n", encoding="utf-8")
    for args in (("classify", "--devdoc", d, "a.py"), ("total", "--devdoc", d, listing)):
        p = _cli(*args)
        assert (p.returncode, p.stdout) == (3, ""), args
        assert p.stderr.startswith("size-bins.toml is malformed: "), args


def test_cli_devdoc_missing_exits_1(tmp_path):
    p = _cli("check", "--devdoc", tmp_path / "nope")
    assert (p.returncode, p.stdout) == (1, "")
    assert p.stderr.startswith("size-bins: ")


def test_source_parses_at_python_3_8():
    ast.parse(LIB.read_text(encoding="utf-8"), feature_version=(3, 8))


def test_parse_args_takes_the_wrappers_double_dash():
    # size-bins.sh always passes `--` before the paths (a path may start with `-`).
    # Python 3.12's argparse refuses a `--` ahead of a nargs="*" positional; the
    # parser must split it off itself, on every Python 3.8+.
    assert sb._parse_args(["check", "--devdoc", "d", "--"]).args == []
    a = sb._parse_args(["classify", "--devdoc", "d", "--", "a.py", "-x.md", "--"])
    assert (a.mode, a.devdoc, a.args) == ("classify", "d", ["a.py", "-x.md", "--"])
    assert sb._parse_args(["total", "--devdoc", "d", "--", "l.txt"]).args == ["l.txt"]
