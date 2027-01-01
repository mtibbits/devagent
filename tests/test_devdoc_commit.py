"""#1388: the item rules of scripts/lib/devdoc_commit.py. The script that uses them is
tested in tests/devdoc-commit-target.bats."""

import importlib.util
import json
import os
import re
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
LIB = REPO / "scripts" / "lib"
SPEC = REPO / "docs" / "specs" / "2026-05-19-devagent-plugin-design.md"
NOW = 1_700_000_000


@pytest.fixture(scope="module")
def dc():
    """Loaded as `python3 -I` starts it: scripts/lib is not on the import path."""
    assert str(LIB) not in sys.path
    spec = importlib.util.spec_from_file_location("devdoc_commit",
                                                  LIB / "devdoc_commit.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.mark.parametrize("path, projects, want", [
    ("p/Issue-1/analysis/x.txt", ["p"], "p/Issue-1"),
    ("p/Captures/idea/draft.md", ["p"], "p/Captures/idea"),
    ("p/Captures/loose.md", ["p"], "p/Captures/loose.md"),
    ("p/StatusReports/r.md", ["p"], "p/StatusReports"),
    ("p/note.md", ["p"], "p/note.md"),
    ("p/WBS.md", ["p"], "p/WBS.md"),
    ("p/WBS-ownership.jsonl", ["p"], "p/WBS.md"),
    ("p/templates/potholes.md", ["p"], "p/templates/potholes.md"),
    ("p/templates/mr.md", ["p"], "p/templates"),
    ("templates/potholes.md", ["p"], "templates/potholes.md"),
    ("WBS.md", ["p"], "WBS.md"),
    ("q/Captures/x/y", ["p"], "q"),
    ("Issue-1/x", ["."], "Issue-1"),
    ("p/q/Issue-1/x", ["p", "p/q"], "p/q/Issue-1"),
    ("a/Issue-1/x", [".", "a"], "a/Issue-1"),       # both one character long
    ("a/Issue-1/x", ["a", "."], "a/Issue-1"),
    ("p/.devagent-wbs.lock/holder", ["p"], None),
    ("p/Issue-1/.devagent-wbs-x", ["p"], None),
    ("p/a b [1]\n\u00e9/f", ["p"], "p/a b [1]\n\u00e9"),
    ("pq/x", ["p"], "pq"),
])
def test_grouping(dc, path, projects, want):
    got = dc.group(path, projects)
    assert (got and got[0]) == want


def _judge(dc, item, unread=None, home="p", loose=""):
    repo = {"quiet": "90", "state": "", "branch": "", "loose": loose, "loosetext": "t"}
    return dc.judge_item(item, home, None, [("??", item + "/f")], unread, repo,
                         {"p": [["p", "", ""]]}, [], NOW)


@pytest.fixture()
def item(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "p" / "i").mkdir(parents=True)
    f = tmp_path / "p" / "i" / "f"
    f.write_bytes(b"x")
    os.utime(f, (NOW - 5400, NOW - 5400))
    return f


def test_age_boundary(dc, item):
    assert _judge(dc, "p/i") == (5400, [])
    os.utime(item, (NOW - 5399, NOW - 5399))
    assert [h[0] for h in _judge(dc, "p/i")[1]] == ["busy"]
    os.utime(item, (NOW + 60, NOW + 60))
    assert _judge(dc, "p/i")[1] == [("busy", "changed at a time in the future")]


def test_a_vanished_file_is_busy(dc, item, monkeypatch):
    real = os.listdir
    monkeypatch.setattr(os, "listdir", lambda p: real(p) + ["gone"])
    assert _judge(dc, "p/i")[1] == [("busy", "changed 0 min ago")]


def test_unreadable_is_held(dc, item, monkeypatch):
    def deny(path, *a):
        raise PermissionError(path)
    with monkeypatch.context() as m:
        m.setattr(os, "access", lambda p, mode: False)
        assert _judge(dc, "p/i")[1] == [("unreadable", "cannot read p/i/f")]
    with monkeypatch.context() as m:
        m.setattr(os, "listdir", deny)
        # not busy
        assert _judge(dc, "p/i") == (None, [("unreadable", "cannot read p/i")])
    assert _judge(dc, "p/i", unread="p/i/s")[1] == [("unreadable", "cannot read p/i/s")]


def test_a_refused_open_is_retried_on_windows_only(dc, item, monkeypatch):
    tries = []

    def refuse(times):
        def fake(path, *a, **k):
            tries.append(path)
            if len(tries) <= times:
                raise PermissionError(path)
            return open(path, *a, **k)
        tries.clear()
        return fake
    monkeypatch.setattr(dc, "RETRY", 0.1)
    monkeypatch.setattr(dc, "WINDOWS", True)
    monkeypatch.setattr(dc, "open", refuse(1), raising=False)
    assert _judge(dc, "p/i") == (5400, [])
    assert len(tries) == 2
    monkeypatch.setattr(dc, "open", refuse(10 ** 6), raising=False)
    assert _judge(dc, "p/i")[1] == [("unreadable", "cannot read p/i/f")]
    assert len(tries) > 1
    monkeypatch.setattr(dc, "WINDOWS", False)
    monkeypatch.setattr(dc, "open", refuse(1), raising=False)
    assert _judge(dc, "p/i")[1] == [("unreadable", "cannot read p/i/f")]
    assert len(tries) == 1


def test_a_file_replaced_during_the_content_check_is_busy(dc, item, monkeypatch):
    def gone(path, *a, **k):
        raise FileNotFoundError(path)
    monkeypatch.setattr(dc, "open", gone, raising=False)
    assert _judge(dc, "p/i") == (0, [("busy", "changed 0 min ago")])


def test_an_item_of_no_project_needs_an_allowed_project(dc, item):
    """The script says why nothing there may be committed; a project's own has its own."""
    assert _judge(dc, "p/i", home=None) == (5400, [])
    for why in ("off", "trust"):
        assert _judge(dc, "p/i", home=None, loose=why)[1] == [(why, "t")]
        assert _judge(dc, "p/i", loose=why)[1] == []


@pytest.mark.parametrize("line, path", [
    ("warning: could not open directory 'p/x y'z/': Permission denied", "p/x y'z"),
    ("p/i/f: Permission denied", "p/i/f"),
    ("warning: something else", None),
])
def test_what_git_could_not_read(dc, line, path):
    hit = dc.UNREAD.fullmatch(line)
    assert (hit and (hit[1] or hit[2])) == path


def test_a_folder_above_the_items(dc):
    paths = ("p", "p/Captures", "p/templates", "templates", "p/i", "q", "p/i/s", "r")
    above = [p for p in paths if dc.holds_items(p, ["p", "r/s"])]
    assert above == ["p", "p/Captures", "p/templates", "templates", "r"]


@pytest.mark.parametrize("text, hit", [
    (b"-----BEGIN RSA PRIVATE KEY-----", True), (b"-----BEGIN PRIVATE KEY-----", True),
    (b"-----BEGIN OPENSSH PRIVATE KEY-----", True),
    (b"-----BEGIN PGP PRIVATE KEY BLOCK-----", True),
    (b"-----BEGIN PUBLIC KEY-----", False), (b"a PRIVATE KEY", False)])
def test_key_pattern(dc, item, text, hit):
    item.write_bytes(b"x\n" + text + b"\n")
    os.utime(item, (NOW - 9000, NOW - 9000))
    assert [h[0] for h in _judge(dc, "p/i")[1]] == (["key"] if hit else [])


def test_a_key_across_two_blocks_is_found(dc, item, monkeypatch):
    monkeypatch.setattr(dc, "BLOCK", 256)
    for at in range(180, 260, 7):
        item.write_bytes(b"x" * at + b"-----BEGIN RSA PRIVATE KEY-----\n")
        os.utime(item, (NOW - 9000, NOW - 9000))
        assert [h[0] for h in _judge(dc, "p/i")[1]] == ["key"], at


def test_lock_and_temp_files_stay_out_of_the_commit(dc, item, tmp_path):
    """The pathspecs leave out what the walk leaves out: a folder's content too."""
    dc.write_specs(str(tmp_path), 0, "p/i", "p", None, [("??", "p/i/f")], {"p": []})
    specs = dc.fields(str(tmp_path / "specs.0"))
    assert specs == [":(top,literal)p/i", ":(top,exclude,glob)**/.devagent-wbs[-.]*",
                     ":(top,exclude,glob)**/.devagent-wbs[-.]*/**"]


def test_naming_lifts_exactly_four(dc):
    lifted = {w for w, (lifts, _) in dc.HOLDS.items() if lifts}
    assert lifted == {"busy", "large", "key", "deleted"}


def test_result_table(dc):
    def result(mode, *why):
        holds = [{"why": w} for w in why]
        return dc.result_of([{"type": "item", "holds": holds}], mode)[0]
    normal = {w for w in dc.HOLDS if result("commit", w) == "done"}
    assert normal == {"busy", "off"}
    assert {w for w in dc.HOLDS if result("commit", "busy", w) != "done"} == set()
    assert result("commit", "off", "large") == "incomplete"
    assert {w for w in dc.HOLDS if result("list", w) != "done"} == {"time"}
    for why, want in (("off", "done"), ("bad-repo", "incomplete"),
                      ("unseen", "incomplete")):
        assert dc.result_of([{"type": "note", "why": why}], "list")[0] == want


def test_records_are_ascii_and_exact(dc, tmp_path, capsys):
    (tmp_path / "log").touch()
    name = "p/a\u00e9\x1b\udcff"
    dc.say_item(str(tmp_path), name, "held", 5, [("busy", "x\x1b\udcffy")])
    line = capsys.readouterr().out
    assert line.isascii() and line.endswith("}\n")
    assert json.loads(line)["name"] == name
    assert json.loads(line)["holds"][0]["text"] == "x??y"


def test_every_hold_is_in_the_spec(dc):
    """Both ways: the spec's table and HOLDS name the same holds with the same effects."""
    table = SPEC.read_text("utf-8").split("<!-- devdoc-commit holds -->")[1]
    rows = re.findall(r"^  \| `([a-z]+)` \|.*\| (yes|no) \| (yes|no) \|$",
                      table.split("\n\n")[0], re.M)
    assert {k: (a == "yes", b == "yes") for k, a, b in rows} == dc.HOLDS
    assert len(rows) == len(dc.HOLDS)


def test_the_spec_names_the_script(dc):
    text = SPEC.read_text("utf-8")
    steps = text.split("- **Per-step commits (#1055).**")[1].split("\n\n")[0]
    assert "devdoc-commit-target.sh" in steps
    row = "| `commit_devdoc` | `cleanup.sh`"
    gate = next(x for x in text.splitlines() if x.startswith(row))
    assert "`devdoc-commit-target.sh`" in gate
    for result, status in dc.RESULT.items():
        assert "`%s` (exit %d)" % (result, status) in text
