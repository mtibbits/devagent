"""Tests for scripts/lib/preship-delta-check.py (#1241): the carry rules.

Every report here is read by the real preship_report_parse, so its records are
the parser's own. The tracked listing (tests/fixtures/preship-delta/tree.txt) and
the fixture reports are synthetic.
"""
import importlib.util
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
FIX = REPO / "tests" / "fixtures" / "preship-delta"
LIB = REPO / "scripts" / "lib" / "preship-delta-check.py"
PARSER = REPO / "scripts" / "lib" / "preship-report.sh"


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


pdc = _load("preship_delta_check", LIB)

FROM = "1" * 40
PIN = "2" * 40
SHA = b"89abcdef0123456789abcdef0123456789abcdef"
TREE = (FIX / "tree.txt").read_bytes().split()
IDIR = [b"issue.md", b"mr.md", b"checklist.md", b"analysis/2026-01-01-review.md",
        b"preship.md"]

HEAD = b"context: subagent\nmodel: fable\n# Preship verification: Issue-7\n\n"
TAIL = (b"## 3. Push preview: PASS\nClean.\n\n"
        b"## 4. Evidence cross-check: PASS\nGreen.\n\n"
        b"## 5. Spec-touch: PASS\nMatches.\n\n"
        b"Pinned head: 0123456789abcdef0123456789abcdef01234567\n"
        b"Tree at end: clean\nVerdict: PASS\n")


def _ctx(from_paths=TREE, pin_paths=TREE, changes=(), idir=IDIR, prefix=b""):
    return pdc.Context(FROM, PIN, from_paths, pin_paths, changes, idir, prefix)


def _report(criteria=b"", findings=b""):
    return (HEAD + b"## 1. Acceptance criteria executed: PASS\n\n" + criteria
            + b"\n## 2. Findings applied and committed: PASS\n\n" + findings
            + b"\n" + TAIL)


def _records(report, tmp_path):
    """preship_report_parse's records for the report bytes."""
    path = tmp_path / "parsed-report.md"
    path.write_bytes(report)
    run = subprocess.run(
        ["bash", "-c", 'source "$1" && preship_report_parse "$2"', "_",
         str(PARSER), str(path)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    return run.stdout


def _items(report, tmp_path):
    return [(i.section, i.label, i.entry, i.carried_from)
            for i in pdc.read_items(report, _records(report, tmp_path))]


def _reasons(report, tmp_path, ctx):
    """{label: carriable's answer}; an item with no entry answers "no entry"."""
    return {i.label: ("no entry" if i.entry is None
                      else pdc.carriable(i.section, i.entry, ctx))
            for i in pdc.read_items(report, _records(report, tmp_path))}


def _nul(paths):
    return b"".join(p + b"\0" for p in paths)


def _list(tmp_path, report, records=None, changes=(), idir=IDIR, tree=TREE,
          pin_tree=None, prefix="", edit=None):
    """Run the list entry as a caller does; edit(argv, files) may spoil the call."""
    files = {
        "report": report,
        "records": _records(report, tmp_path) if records is None else records,
        "changes": _nul(changes),
        "from-tree": _nul(tree),
        "pin-tree": _nul(tree if pin_tree is None else pin_tree),
        "idir": _nul(idir),
    }
    argv = []
    for name in files:
        argv += ["--" + name, str(tmp_path / name)]
    argv += ["--prefix", prefix, "--from", FROM, "--pin", PIN]
    if edit is not None:
        edited = edit(argv, files)
        argv = argv if edited is None else edited
    for name, data in files.items():
        if data is not None:
            (tmp_path / name).write_bytes(data)
    return subprocess.run([sys.executable, "-I", str(LIB), "list"] + argv,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)


# --- the entry --------------------------------------------------------------------

AC_LABEL = b"AC1. Reader"
AC_ENTRY = b"### AC1. Reader\nPASS.\ntests: tests/a.bats::reads"
AC = AC_ENTRY + b"\n"
F_LABEL = b"F1. MAJOR: stale"
F_ENTRY = b"### F1. MAJOR: stale\nLocated in `scripts/x.sh`.\nfix files: scripts/x.sh"
F = F_ENTRY + b"\n"
INDENTED = b"### AC1. Reader\n carried from " + SHA + b"\ntests: tests/a.bats::reads"


def _carried(entry, fence=b"````", close=None, after=b""):
    head = entry.split(b"\n", 1)[0]
    return (head + b"\ncarried from " + SHA + b"\n" + fence + b"\n" + entry + b"\n"
            + (fence if close is None else close) + b"\n" + after)


ENTRY_CASES = [
    ("plain criterion", AC, b"", [(1, AC_LABEL, AC_ENTRY, None)]),
    ("plain finding", b"", F, [(2, F_LABEL, F_ENTRY, None)]),
    ("blank lines after the evidence line", AC + b"\n  \n\t\n", b"",
     [(1, AC_LABEL, AC_ENTRY, None)]),
    ("file order across sections",
     AC + b"\n### AC2. Second\ntests: tests/b.bats::second\n", F,
     [(1, AC_LABEL, AC_ENTRY, None),
      (1, b"AC2. Second", b"### AC2. Second\ntests: tests/b.bats::second", None),
      (2, F_LABEL, F_ENTRY, None)]),
    ("CRLF line ends are dropped", AC.replace(b"\n", b"\r\n"), b"",
     [(1, AC_LABEL, AC_ENTRY, None)]),
    ("two evidence lines", AC + b"tests: tests/b.bats::again\n", b"",
     [(1, AC_LABEL, None, None)]),
    ("the other section's kind in a criterion",
     b"### AC1. Reader\nfix files: scripts/x.sh\n", b"", [(1, AC_LABEL, None, None)]),
    ("the other section's kind in a finding",
     b"", b"### F1. MAJOR: stale\ntests: tests/a.bats::reads\n",
     [(2, F_LABEL, None, None)]),
    ("text after the evidence line", AC + b"\nAlso read by hand.\n", b"",
     [(1, AC_LABEL, None, None)]),
    ("no evidence line", b"### AC1. Reader\n- ran it by hand\n", b"",
     [(1, AC_LABEL, None, None)]),
    ("carried criterion", _carried(AC_ENTRY), b"", [(1, AC_LABEL, AC_ENTRY, SHA)]),
    ("carried finding in a tilde fence", b"", _carried(F_ENTRY, b"~~~"),
     [(2, F_LABEL, F_ENTRY, SHA)]),
    ("carried, blank lines around the fence",
     b"### AC1. Reader\n\ncarried from " + SHA + b"\n\n```\n" + AC_ENTRY
     + b"\n```\n\n", b"", [(1, AC_LABEL, AC_ENTRY, SHA)]),
    ("carried, closed by a longer run", _carried(AC_ENTRY, b"```", b"`````"), b"",
     [(1, AC_LABEL, AC_ENTRY, SHA)]),
    ("an unclosed fence", b"### AC1. Reader\ncarried from " + SHA + b"\n````\n" + AC,
     b"", [(1, AC_LABEL, None, SHA)]),
    ("a shorter run does not close the fence", _carried(AC_ENTRY, b"````", b"```"), b"",
     [(1, AC_LABEL, None, SHA)]),
    ("a fence that does not start with the item's own heading",
     _carried(AC_ENTRY).replace(b"````\n### AC1. Reader", b"````\n### AC9. Other"), b"",
     [(1, AC_LABEL, None, SHA)]),
    ("a fence that stops short of the evidence line",
     _carried(b"### AC1. Reader\nPASS."), b"", [(1, AC_LABEL, None, SHA)]),
    ("a fence that ends with the other section's kind",
     _carried(b"### AC1. Reader\nfix files: scripts/x.sh"), b"",
     [(1, AC_LABEL, None, SHA)]),
    ("a blank line after the evidence line inside the fence",
     _carried(AC_ENTRY + b"\n"), b"", [(1, AC_LABEL, None, SHA)]),
    ("text after the fence", _carried(AC_ENTRY, after=b"Still true at the pin.\n"), b"",
     [(1, AC_LABEL, None, SHA)]),
    ("a second carried from line", _carried(AC_ENTRY, after=b"carried from " + SHA + b"\n"),
     b"", [(1, AC_LABEL, None, SHA)]),
    ("no fence after the carried from line",
     b"### AC1. Reader\ncarried from " + SHA + b"\ntests: tests/a.bats::reads\n", b"",
     [(1, AC_LABEL, None, SHA)]),
    ("an indented carried from line is the item's own text", INDENTED + b"\n", b"",
     [(1, AC_LABEL, INDENTED, None)]),
]


@pytest.mark.parametrize("criteria,findings,want",
                         [c[1:] for c in ENTRY_CASES], ids=[c[0] for c in ENTRY_CASES])
def test_1241_entry(tmp_path, criteria, findings, want):
    assert _items(_report(criteria, findings), tmp_path) == want


def test_1241_entry_is_the_report_bytes(tmp_path):
    # A plain entry is the report's own bytes, from the heading through the
    # evidence line the parser recorded.
    report = _report(AC, F)
    a, f = report.index(b"### AC1."), report.index(b"### F1.")
    slices = [report[a:report.index(b"\n", report.index(b"tests: "))],
              report[f:report.index(b"\n", report.index(b"fix files: "))]]
    assert slices == [AC_ENTRY, F_ENTRY]
    assert [i[2] for i in _items(report, tmp_path)] == slices


# --- rule 1: paths ----------------------------------------------------------------

def _crit(tests, body=b""):
    return b"### AC1. Reader\n" + body + b"tests: " + tests


def _find(fix, body=b"Located.\n", label=b"F1. MAJOR: stale"):
    return b"### " + label + b"\n" + body + b"fix files: " + fix


DOC = b"devdoc/Issue-7/probe.bats"
SIB = b"devdoc/Issue-70/probe.bats"
PATH_CASES = [
    ("criterion ok", 1, _crit(b"tests/a.bats::reads; tests/test_views.py::T::t[a-1]"), {}, None),
    ("finding ok", 2, _find(b"scripts/x.sh, docs/a.md"), {}, None),
    ("criterion not tracked at from", 1, _crit(b"tests/a.bats::reads; tests/new.bats::x"),
     {"pin_paths": TREE + [b"tests/new.bats"]}, "tests/new.bats is not tracked at 1111111"),
    ("criterion not tracked at the pin", 1, _crit(b"tests/a.bats::reads"),
     {"pin_paths": [p for p in TREE if p != b"tests/a.bats"]},
     "tests/a.bats is not tracked at 2222222"),
    ("criterion tracked nowhere", 1, _crit(b"tests/gone.bats::x"), {},
     "tests/gone.bats is not tracked at 1111111"),
    ("criterion in the issue directory", 1, _crit(DOC + b"::probe"),
     {"from_paths": TREE + [DOC], "pin_paths": TREE + [DOC], "prefix": b"devdoc/Issue-7"},
     "devdoc/Issue-7/probe.bats is in the issue directory"),
    ("the prefix may end with a slash", 1, _crit(DOC + b"::probe"),
     {"from_paths": TREE + [DOC], "pin_paths": TREE + [DOC], "prefix": b"devdoc/Issue-7/"},
     "devdoc/Issue-7/probe.bats is in the issue directory"),
    ("a sibling directory is outside the prefix", 1, _crit(SIB + b"::probe"),
     {"from_paths": TREE + [SIB], "pin_paths": TREE + [SIB], "prefix": b"devdoc/Issue-7"},
     None),
    ("an empty prefix holds no path", 1, _crit(DOC + b"::probe"),
     {"from_paths": TREE + [DOC], "pin_paths": TREE + [DOC]}, None),
    ("criterion changed", 1, _crit(b"tests/a.bats::reads; tests/b.bats::x"),
     {"changes": [b"tests/b.bats"]}, "tests/b.bats changed since 1111111"),
    ("a name holding '; ' stays one test", 1,
     _crit(b"tests/a.bats::first; tests/b.bats::a name with ; inside; then more"), {}, None),
    ("the test after such a name is still read", 1,
     _crit(b"tests/a.bats::a name with ; inside; tests/b.bats::x"),
     {"changes": [b"tests/b.bats"]}, "tests/b.bats changed since 1111111"),
    ("finding not tracked", 2, _find(b"scripts/x.sh, scripts/gone.sh"), {},
     "scripts/gone.sh is not tracked at 1111111"),
    ("finding not tracked at the pin", 2, _find(b"scripts/x.sh"),
     {"pin_paths": [p for p in TREE if p != b"scripts/x.sh"], "changes": [b"scripts/x.sh"]},
     "scripts/x.sh is not tracked at 2222222"),
    ("finding in the issue directory", 2, _find(DOC),
     {"from_paths": TREE + [DOC], "pin_paths": TREE + [DOC], "prefix": b"devdoc/Issue-7",
      "changes": [DOC]}, "devdoc/Issue-7/probe.bats is in the issue directory"),
    ("finding changed", 2, _find(b"scripts/x.sh, docs/a.md"), {"changes": [b"docs/a.md"]},
     "docs/a.md changed since 1111111"),
    ("fix files split on ', ' only", 2, _find(b"scripts/x.sh,docs/a.md"), {},
     "scripts/x.sh,docs/a.md is not tracked at 1111111"),
]


@pytest.mark.parametrize("section,entry,ctx,want",
                         [c[1:] for c in PATH_CASES], ids=[c[0] for c in PATH_CASES])
def test_1241_paths(section, entry, ctx, want):
    assert pdc.carriable(section, entry, _ctx(**ctx)) == want


def test_1241_paths_split_tests():
    assert pdc.split_tests(
        b"tests/a.bats::first; tests/b.bats::a name with ; inside; then more; "
        b"tests/test_views.py::TestRead::test_plain[lf-1]") == [
            (b"tests/a.bats", b"first"),
            (b"tests/b.bats", b"a name with ; inside; then more"),
            (b"tests/test_views.py", b"TestRead::test_plain[lf-1]")]


# --- rule 2: a criterion's form -----------------------------------------------------

MORE = "holds more than its tests line"
FORM_CASES = [
    ("heading then tests", b"", None),
    ("PASS. between", b"PASS.\n", None),
    ("blank lines do not count", b"\nPASS.\n\n", None),
    ("a second line", b"PASS.\nAll five legs ran.\n", MORE),
    ("a bullet", b"- ran the leg by hand\n", MORE),
    ("prose after PASS. on its line", b"PASS. All five legs ran.\n", MORE),
    ("PASS with no full stop", b"PASS\n", MORE),
    ("PASS. with a trailing space", b"PASS. \n", MORE),
    # A fence the parser opens is refused first, as "holds a fence"
    # (test_1241_fence_and_verdict_refused). These two it does not open.
    ("a fence indented four spaces", b"    ```\n    bats tests/a.bats\n    ```\n", MORE),
    ("a backtick run closed on its own line", b"```bats tests/a.bats```\n", MORE),
    ("a deferred to CI at merge: line", b"deferred to CI at merge: unit (ubuntu)\n", MORE),
    ("a transcript reference", b"See analysis/2026-01-01-run.txt.\n", MORE),
]


@pytest.mark.parametrize("body,want", [c[1:] for c in FORM_CASES],
                         ids=[c[0] for c in FORM_CASES])
def test_1241_criterion_form(body, want):
    assert pdc.carriable(1, _crit(b"tests/a.bats::reads", body), _ctx()) == want


# --- rule 3: mentions ---------------------------------------------------------------

def _names(token, k):
    return "%s names %d tracked paths" % (token, k)


def _idir(token):
    return "mentions the issue-directory file " + token


TOKEN_CASES = [
    # not mentions
    (2, b"N/A", None),
    (2, b"1/1", None),
    (2, b"and/or", None),
    (2, b"e.g.", None),
    (2, b"acme/widgets", None),
    (2, b"v5.0.0", None),
    (2, b"job.attempts", None),
    (2, b"/", None),
    (2, b"...", None),
    # refused
    (2, b"mr.md", _idir("mr.md")),
    (2, b"scripts/gone.sh", _names("scripts/gone.sh", 0)),
    (2, b"wbs-parser.py", _names("wbs-parser.py", 2)),
    (2, b"+a.bats", _names("+a.bats", 0)),
    (2, b"notes.txt", _names("notes.txt", 0)),
    (2, b"scripts/", _names("scripts/", 0)),
    (2, b"https://example.org/a.md", _names("https://example.org/a.md", 0)),
    (2, b"analysis/2026-01-01-review.md", _idir("analysis/2026-01-01-review.md")),
    (2, b".../devdoc/Issue-7/checklist.md", _idir(".../devdoc/Issue-7/checklist.md")),
    (2, b"commands/preship.md", _idir("commands/preship.md")),
    # decorated basenames: a possessive, a multi-part line reference, a #L anchor,
    # curly quotes and a dash around the token are cut before the token is read
    (2, b"mr.md's", _idir("mr.md")),
    (2, b"`mr.md`'s", _idir("mr.md")),
    (2, b"mr.md\xe2\x80\x99s", _idir("mr.md")),
    (2, b"`mr.md:21,30`", _idir("mr.md")),
    (2, b"preship.md's", _idir("preship.md")),
    (2, b"tool.sh's", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh:12:5", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh#L12", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh#L12-L20", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"\xe2\x80\x9ctool.sh\xe2\x80\x9d", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh\xe2\x80\x94", "mentions scripts/tool.sh, which fix files omits"),
    # any other decoration: a tracked-extension file name inside the token is a
    # mention, so an unrecognised form refuses rather than carries
    (2, b"_tool.sh_", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"|tool.sh|", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh-based", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh#L12C5", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh@a59269b", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"<code>tool.sh</code>", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"~~tool.sh~~", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh\xe2\x80\xa6", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh/", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh:12:5-9", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh:12-14,20-22", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh\xe2\x80\x94which", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"tool.sh:12\xe2\x80\x9314", "mentions scripts/tool.sh, which fix files omits"),
    (2, b"|mr.md|", _idir("mr.md")),
    (2, b"mr.md#testing", _idir("mr.md")),
    (2, b"mr.md-only", _idir("mr.md")),
    (2, b"mr.md:21-25,30-34", _idir("mr.md")),
    (2, b"_mr.md_", _idir("mr.md")),
    (2, b"preship.md#L3C2", _idir("preship.md")),
    # resolved
    (2, b"`scripts/x.sh:320`,", None),
    (2, b"(docs/a.md).", None),
    (2, b"docs/a.md:12-14", None),
    (2, b"./scripts/x.sh", None),
    (2, b"**x.sh**:", None),
    (2, b"scripts/x.sh::reads_once", None),
    (2, b"x.sh's", None),
    (2, b"x.sh:12\xe2\x80\x9314", None),
    # a criterion's heading is read too; a resolved mention needs no fix files line
    (1, b"`tool.sh`", None),
    (1, b"tests/b.bats", None),
    (1, b"mr.md", _idir("mr.md")),
    (1, b"wbs-parser.py", _names("wbs-parser.py", 2)),
    (1, b"scripts/gone.sh", _names("scripts/gone.sh", 0)),
]


@pytest.mark.parametrize("section,token,want", TOKEN_CASES,
                         ids=["%d-%02d" % (c[0], n) for n, c in enumerate(TOKEN_CASES)])
def test_1241_mention_tokens(section, token, want):
    if section == 1:
        entry = b"### AC1. Reads " + token + b" first\ntests: tests/a.bats::reads"
    else:
        entry = _find(b"scripts/x.sh, docs/a.md", b"Located " + token + b" here.\n")
    assert pdc.carriable(section, entry, _ctx()) == want


FINDING_CASES = [
    ("its fix files by path and by unique basename",
     _find(b"scripts/x.sh, docs/guide.md",
           b"Located in `scripts/x.sh:12` and guide.md.\n\nx.sh now reads the listing once.\n"),
     None),
    ("another tracked file by path",
     _find(b"scripts/x.sh", b"Located in `scripts/x.sh`; `tests/b.bats` covers it.\n"),
     "mentions tests/b.bats, which fix files omits"),
    ("another tracked file by unique basename",
     _find(b"scripts/x.sh", b"Located in x.sh, called from tool.sh.\n"),
     "mentions scripts/tool.sh, which fix files omits"),
    ("another tracked file in the heading",
     _find(b"scripts/x.sh", label=b"F1. MAJOR: docs/guide.md is stale"),
     "mentions docs/guide.md, which fix files omits"),
    # As a mention commands/preship.md is refused (test_1241_mention_tokens).
    ("the evidence line itself is not read for mentions",
     _find(b"scripts/x.sh, commands/preship.md"), None),
]


def test_1241_idir_names_without_tracked_md():
    # an issue-directory name is a mention even when no tracked file shares its
    # extension
    ctx = _ctx(from_paths=[b"src/a.c", b"README.rst"], pin_paths=[b"src/a.c", b"README.rst"])
    entry = _find(b"src/a.c", b"Located. mr.md keeps the box unchecked; preship.md too.\n")
    assert pdc.carriable(2, entry, ctx) == _idir("mr.md")


@pytest.mark.parametrize("side", ["from", "pin"])
def test_1241_mention_tracked_at_one_side(side):
    # a basename tracked at only one of the two commits still resolves
    extra = list(TREE) + [b"scripts/old.sh"]
    ctx = (_ctx(from_paths=extra) if side == "from" else _ctx(pin_paths=extra))
    entry = _find(b"scripts/x.sh", b"Located in x.sh; old.sh calls it.\n")
    assert pdc.carriable(2, entry, ctx) == "mentions scripts/old.sh, which fix files omits"


def test_1241_reason_shows_control_bytes():
    entry = _find(b"scripts/\x01x.sh", b"Located.\n")
    assert pdc.carriable(2, entry, _ctx()) == "scripts/?x.sh is not tracked at 1111111"


def test_1241_issue_directory_path_itself():
    entry = _find(b"docs/a.md", b"Located.\n")
    assert pdc.carriable(2, entry, _ctx(prefix=b"docs/a.md")) == "docs/a.md is in the issue directory"


@pytest.mark.parametrize("entry,want", [c[1:] for c in FINDING_CASES],
                         ids=[c[0] for c in FINDING_CASES])
def test_1241_finding_mentions(entry, want):
    assert pdc.carriable(2, entry, _ctx()) == want


def test_1241_real_shapes(tmp_path):
    # Synthetic entries in the shapes of two real reports' items: a criterion
    # with prose and bullets around its verdict; a finding that names only its
    # fix files among commit ids, hunk headers, numbers and a quoted command; one
    # that quotes a diff line; one that cites mr.md.
    report = (FIX / "real-shapes.md").read_bytes()
    assert _reasons(report, tmp_path, _ctx()) == {
        b"AC3. Retry limit": MORE,
        b"F1. MAJOR (review 2): a job retried past its limit was logged as done": None,
        b"F2. Review Important 1: the cache warm-up step has no timing rows":
            _names("+issue-resolve.bats", 0),
        b"F3. Redmr MAJOR 2: one runner alone produced the warm-up figures":
            _idir("mr.md"),
    }


# --- fences and Verdict lines -------------------------------------------------------

OPENER_CASES = [
    (b"```", (b"`", 3)),
    (b"~~~", (b"~", 3)),
    (b"`````", (b"`", 5)),
    (b"~~~~", (b"~", 4)),
    (b" ```", (b"`", 3)),
    (b"  ~~~", (b"~", 3)),
    (b"   ````", (b"`", 4)),
    (b"    ```", None),
    (b"\t```", None),
    (b"```text", (b"`", 3)),
    (b"``` bats -x", (b"`", 3)),
    (b"```   ", (b"`", 3)),
    (b"~~~ text", (b"~", 3)),
    (b"~~~ a `b` ~~~", (b"~", 3)),
    (b"~~~```", (b"~", 3)),
    (b"```~~~", (b"`", 3)),
    (b"```a`b", None),
    (b"``` `x`", None),
    (b"```x```", None),
    (b"``", None),
    (b"~~", None),
    (b"``~", None),
    (b"x ```", None),
    (b"- ```", None),
    (b"> ~~~", None),
]


def _parser_evidence(lines, tmp_path):
    """Does the parser record the tests line that follows these lines in an item?"""
    report = b"## 1. A: PASS\n### X\n" + b"\n".join(lines) + b"\ntests: tests/a.bats::t\n"
    return b"\nevidence 1 tests " in _records(report, tmp_path)


@pytest.mark.parametrize("line,want", OPENER_CASES,
                         ids=["opener-%02d" % n for n in range(len(OPENER_CASES))])
def test_1241_fence_openers(tmp_path, line, want):
    assert pdc.fence_open(line) == want
    # The row itself is the parser's answer: an opener swallows the next line.
    assert _parser_evidence([line], tmp_path) is (want is None)


CLOSER_CASES = [
    # the opener's line, its character and length, the candidate closer
    (b"```", b"`", 3, b"```", True),
    (b"```", b"`", 3, b"`````", True),
    (b"```", b"`", 3, b"``", False),
    (b"```", b"`", 3, b"~~~", False),
    (b"```", b"`", 3, b"   ```", True),
    (b"```", b"`", 3, b"    ```", False),
    (b"```", b"`", 3, b"``` \t", True),
    (b"```", b"`", 3, b"```x", False),
    (b"```", b"`", 3, b"``` x", False),
    (b"```text", b"`", 3, b"```", True),
    (b"````", b"`", 4, b"```", False),
    (b"````", b"`", 4, b"````", True),
    (b"  ````", b"`", 4, b"`````  ", True),
    (b"~~~", b"~", 3, b"~~~", True),
    (b"~~~", b"~", 3, b"```", False),
    (b"~~~", b"~", 3, b"~~~~", True),
    (b"~~~", b"~", 3, b"~~~ x", False),
    (b"~~~~", b"~", 4, b"~~~", False),
]


@pytest.mark.parametrize("opener,char,length,line,want", CLOSER_CASES,
                         ids=["closer-%02d" % n for n in range(len(CLOSER_CASES))])
def test_1241_fence_closers(tmp_path, opener, char, length, line, want):
    assert pdc.fence_close(line, char, length) is want
    # The parser's answer: a closed fence lets the next line be recorded.
    assert _parser_evidence([opener, line], tmp_path) is want


FENCE = "holds a fence"
VERDICT = "holds a Verdict line"
RUN = b"```\n$ bats tests/a.bats\nok 1 reads\n```\n"
REFUSED_CASES = [
    ("a criterion with an inner fence", 1, _crit(b"tests/a.bats::reads", b"PASS.\n" + RUN),
     {}, FENCE),
    ("a finding with an inner fence", 2, _find(b"scripts/x.sh", b"Located.\n" + RUN), {}, FENCE),
    ("a finding with a tilde fence", 2,
     _find(b"scripts/x.sh", b"~~~ text\nquoted\n~~~\n"), {}, FENCE),
    ("a finding with an opener alone", 2, _find(b"scripts/x.sh", b"  ````\n"), {}, FENCE),
    ("a finding with a column-0 Verdict: FAIL line", 2,
     _find(b"scripts/x.sh", b"Located.\nVerdict: FAIL\n"), {}, VERDICT),
    ("a criterion with a column-0 Verdict: PASS line", 1,
     _crit(b"tests/a.bats::reads", b"Verdict: PASS\n"), {}, VERDICT),
    ("a bold Verdict line", 2, _find(b"scripts/x.sh", b"**Verdict:** FAIL\n"), {}, VERDICT),
    ("a fence is named before a Verdict line", 2,
     _find(b"scripts/x.sh", b"Verdict: FAIL\n" + RUN), {}, FENCE),
    ("a path reason is named before a fence", 2, _find(b"scripts/x.sh", RUN),
     {"changes": [b"scripts/x.sh"]}, "scripts/x.sh changed since 1111111"),
    ("an indented Verdict line is not at column 0", 2,
     _find(b"scripts/x.sh", b"Located.\n  Verdict: FAIL\n"), {}, None),
    ("an inline backtick run is not a fence", 2,
     _find(b"scripts/x.sh", b"```x.sh``` reads once.\n"), {}, None),
]


@pytest.mark.parametrize("section,entry,ctx,want", [c[1:] for c in REFUSED_CASES],
                         ids=[c[0] for c in REFUSED_CASES])
def test_1241_fence_and_verdict_refused(section, entry, ctx, want):
    assert pdc.carriable(section, entry, _ctx(**ctx)) == want


# --- list ---------------------------------------------------------------------------

def test_1241_list(tmp_path):
    # A carriable criterion and finding, a carried entry that is carriable, a
    # carried entry whose test file changed, and an item with no evidence line.
    report = (FIX / "list-report.md").read_bytes()
    run = _list(tmp_path, report, changes=[b"tests/b.bats", b"docs/a.md"])
    assert (run.returncode, run.stderr) == (0, b"")
    assert run.stdout == (b"1 AC1. The reader takes a plain entry\n"
                          b"1 AC2. The reader takes a carried entry\n"
                          b"2 F1. MAJOR: the tool read a stale listing\n")


def test_1241_list_nothing_to_carry(tmp_path):
    report = (FIX / "list-report.md").read_bytes()
    run = _list(tmp_path, report,
                changes=[b"tests/a.bats", b"tests/b.bats", b"scripts/tool.sh"])
    assert (run.returncode, run.stdout, run.stderr) == (0, b"", b"")


def test_1241_list_check_agree(tmp_path):
    # The bound entries name commands/preship.md and preship.md. list judged
    # them with the issue-directory set mode stored; check (Task 4) calls the
    # same carriable() with that stored set, never a fresh listing.
    report = (FIX / "agree.md").read_bytes()
    stored = [b"issue.md", b"mr.md", b"preship.md"]
    listed = _list(tmp_path, report, idir=stored)
    assert (listed.returncode, listed.stdout) == (
        0, b"1 AC1. The post-check runs before the verdict\n"
           b"2 F3. MINOR: the tool printed a stale count\n")
    checked = _reasons(report, tmp_path, _ctx(idir=stored))
    assert checked == {
        b"AC1. The post-check runs before the verdict": None,
        b"F1. MAJOR: the command skipped the post-check": _idir("commands/preship.md"),
        b"F2. MAJOR: the report was read before it was written": _idir("preship.md"),
        b"F3. MINOR: the tool printed a stale count": None,
    }
    # preship.md is an issue-directory name whether or not the set lists it:
    # supersede has moved it away when mode runs and the artifact is back when
    # check runs, and both must answer alike.
    fresh = [b"issue.md", b"mr.md"]
    assert _list(tmp_path, report, idir=fresh).stdout == listed.stdout
    assert _reasons(report, tmp_path, _ctx(idir=fresh)) == checked


NO_X = [p for p in TREE if p != b"scripts/x.sh"]
INPUT_CASES = [
    ("every input as given", {}, b"1 AC1. Reader\n2 F1. MAJOR: stale\n"),
    ("the change list", {"changes": [b"tests/a.bats"]}, b"2 F1. MAJOR: stale\n"),
    ("the pin listing", {"pin_tree": NO_X}, b"1 AC1. Reader\n"),
    ("the from listing", {"tree": NO_X, "pin_tree": TREE}, b"1 AC1. Reader\n"),
    ("the prefix", {"prefix": "scripts"}, b"1 AC1. Reader\n"),
    ("the prefix with a slash", {"prefix": "scripts/"}, b"1 AC1. Reader\n"),
    ("the issue-directory set", {"idir": [b"notes/x.sh"]}, b"1 AC1. Reader\n"),
]


@pytest.mark.parametrize("given,want", [c[1:] for c in INPUT_CASES],
                         ids=[c[0] for c in INPUT_CASES])
def test_1241_list_reads_each_input(tmp_path, given, want):
    run = _list(tmp_path, _report(AC, F), **given)
    assert (run.returncode, run.stdout, run.stderr) == (0, want, b"")


def test_1241_context_takes_sha_bytes():
    # Task 4 reads both commits from .preship-delta as bytes.
    ctx = pdc.Context(FROM.encode(), PIN.encode(), TREE, TREE, [b"tests/a.bats"], IDIR, b"")
    assert pdc.carriable(1, AC_ENTRY, ctx) == "tests/a.bats changed since 1111111"
    assert pdc.carriable(1, AC_ENTRY.replace(b"a.bats", b"gone.bats"), ctx) == (
        "tests/gone.bats is not tracked at 1111111")


def _drop(option):
    def edit(argv, files):
        at = argv.index("--" + option)
        del argv[at:at + 2]
    return edit


def _set(option, value):
    def edit(argv, files):
        argv[argv.index("--" + option) + 1] = value
    return edit


def _data(name, data):
    def edit(argv, files):
        files[name] = data
    return edit


BAD_INPUT_CASES = [
    ("no arguments", lambda argv, files: []),
    ("a missing option", _drop("idir")),
    ("an option given twice", lambda argv, files: argv[2:] + argv[2:4]),
    ("an unknown option", lambda argv, files: argv + ["--why", "1"]),
    ("a short sha", _set("from", "1111111")),
    ("an upper-case sha", _set("pin", "A" * 40)),
    ("a change list that is not NUL-terminated", _data("changes", b"tests/a.bats\n")),
    ("a listing that is not NUL-terminated", _data("pin-tree", b"\n".join(TREE) + b"\n")),
    ("a report that cannot be read", _data("report", None)),
    ("records of another report", _data("records", b"item 1 5 40 AC1. Reader\n")),
    ("an item record with no label field", _data("records", b"item 1 123\n")),
]


@pytest.mark.parametrize("edit", [c[1] for c in BAD_INPUT_CASES],
                         ids=[c[0] for c in BAD_INPUT_CASES])
def test_1241_list_bad_input(tmp_path, edit):
    # Exit 2 and nothing on stdout: a caller reads stdout only on exit 0.
    run = _list(tmp_path, (FIX / "list-report.md").read_bytes(), edit=edit)
    assert (run.returncode, run.stdout) == (2, b"")
    assert run.stderr != b""


def test_1241_list_other_subcommand_is_usage(tmp_path):
    run = subprocess.run([sys.executable, "-I", str(LIB), "show"],
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    assert (run.returncode, run.stdout) == (2, b"")
    assert run.stderr.startswith(b"usage: ")
