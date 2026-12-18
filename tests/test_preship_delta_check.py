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
SENTENCE = b"The count is carried from the first read."
QUOTED = b"```\ncarried from " + SHA + b"\nPASS, carried from the last run.\n```"


def _claim(line):
    """A criterion that runs its own test and holds this line above it."""
    return b"### AC1. Reader\n" + line + b"\ntests: tests/a.bats::reads\n"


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
    # A carry claim that is not in the carried form gives the item no entry.
    ("an indented carried from line", INDENTED + b"\n", b"", [(1, AC_LABEL, None, None)]),
    ("a capitalised carried from line", _claim(b"Carried from " + SHA), b"",
     [(1, AC_LABEL, None, None)]),
    ("a bulleted carried from line", _claim(b"- carried from " + SHA), b"",
     [(1, AC_LABEL, None, None)]),
    ("a quoted carried from line", _claim(b"> carried from " + SHA), b"",
     [(1, AC_LABEL, None, None)]),
    ("a bold carried from line", _claim(b"**carried from** " + SHA), b"",
     [(1, AC_LABEL, None, None)]),
    ("the words open a line and name no commit", _claim(b"CARRIED  FROM the last full run"),
     b"", [(1, AC_LABEL, None, None)]),
    ("a status line that names the commit", _claim(b"PASS (carried from 89abcde)."), b"",
     [(1, AC_LABEL, None, None)]),
    ("the commit in backticks after the words", _claim(b"PASS. Carried from `89abcde`."),
     b"", [(1, AC_LABEL, None, None)]),
    ("a carried from suffix on the item's heading",
     b"### AC1. Reader (carried from 89abcde)\nPASS.\ntests: tests/a.bats::reads\n", b"",
     [(1, b"AC1. Reader (carried from 89abcde)", None, None)]),
    ("a carried item whose heading claims the carry too",
     _carried(b"### AC1. Reader (carried from 89abcde)\nPASS.\ntests: tests/a.bats::reads"),
     b"", [(1, b"AC1. Reader (carried from 89abcde)", None, SHA)]),
    ("a carried finding whose excerpt holds a claim", b"",
     b"### F1. MAJOR: stale\ncarried from " + SHA + b"\n````\n### F1. MAJOR: stale\n"
     b"  carried from " + SHA + b"\nfix files: scripts/x.sh\n````\n",
     [(2, F_LABEL, None, SHA)]),
    ("a claim in a finding", b"",
     b"### F1. MAJOR: stale\n  carried from " + SHA + b"\nfix files: scripts/x.sh\n",
     [(2, F_LABEL, None, None)]),
    # The words anywhere on a line of the item, whatever stands around them.
    ("the words in a sentence", _claim(SENTENCE), b"", [(1, AC_LABEL, None, None)]),
    ("the words before a word that is no commit id", _claim(b"Not carried from abc123 here."),
     b"", [(1, AC_LABEL, None, None)]),
    ("the words at the end of a longer word", _claim(b"It miscarried from 89abcde on."),
     b"", [(1, AC_LABEL, None, None)]),
    ("a status line with a comma", _claim(b"PASS, carried from the last full run."), b"",
     [(1, AC_LABEL, None, None)]),
    ("a status line with a colon", _claim(b"PASS: carried from the last full run"), b"",
     [(1, AC_LABEL, None, None)]),
    ("a status key", _claim(b"Status: carried from previous run"), b"",
     [(1, AC_LABEL, None, None)]),
    ("the commit id later on the line",
     _claim(b"PASS (carried from the full run at 89abcde)."), b"",
     [(1, AC_LABEL, None, None)]),
    ("a numbered line", _claim(b"1. Carried from the full run"), b"",
     [(1, AC_LABEL, None, None)]),
    ("a non-breaking space between the words",
     _claim(b"PASS, carried\xc2\xa0from the last run"), b"", [(1, AC_LABEL, None, None)]),
    ("a narrow no-break space between the words",
     _claim(b"PASS, carried\xe2\x80\xaffrom the last run"), b"", [(1, AC_LABEL, None, None)]),
    ("a tab and spaces between the words", _claim(b"PASS, carried \t from the last run"),
     b"", [(1, AC_LABEL, None, None)]),
    ("the words on the item's heading with no commit",
     b"### AC1. Reader (carried from last run)\nPASS.\ntests: tests/a.bats::reads\n", b"",
     [(1, b"AC1. Reader (carried from last run)", None, None)]),
    ("the words in a test's name", b"### AC1. Reader\ntests: tests/a.bats::carried from x\n",
     b"", [(1, AC_LABEL, None, None)]),
    # Only a fence, or a longer word after them, keeps the words from claiming.
    ("a longer word after is not the words", _claim(b"carried fromage"), b"",
     [(1, AC_LABEL, _claim(b"carried fromage")[:-1], None)]),
    ("the words inside a fence are quoted text", _claim(QUOTED), b"",
     [(1, AC_LABEL, _claim(QUOTED)[:-1], None)]),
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


# A tests: line the batched run can never show (the post-check's rule 8 would
# always refuse it): carriable refuses it too, so list and check agree.
KIND_CASES = [
    ("a shell script is no test kind", _crit(b"scripts/tool.sh::runs"),
     "unknown test kind scripts/tool.sh"),
    ("a markdown file after a bats one", _crit(b"tests/a.bats::reads; docs/a.md::reads"),
     "unknown test kind docs/a.md"),
    ("a bats path with no :: part", _crit(b"tests/a.bats"), "no test name for tests/a.bats"),
    ("an empty name", _crit(b"tests/a.bats::"), "no test name for tests/a.bats"),
    ("an empty name before a named test", _crit(b"tests/a.bats::; tests/b.bats::x"),
     "no test name for tests/a.bats"),
    ("a pytest file with no node id", _crit(b"tests/test_views.py"),
     "no test name for tests/test_views.py"),
    ("a path reason is named first", _crit(b"tests/gone.txt::x"),
     "tests/gone.txt is not tracked at 1111111"),
    ("the kind is named before the form", _crit(b"scripts/tool.sh::runs", b"PASS.\nMore.\n"),
     "unknown test kind scripts/tool.sh"),
    ("a bats and a pytest test, each named", _crit(
        b"tests/a.bats::reads; tests/test_views.py::TestRead::test_plain[lf-1]"), None),
]


@pytest.mark.parametrize("entry,want", [c[1:] for c in KIND_CASES],
                         ids=[c[0] for c in KIND_CASES])
def test_1241_test_kind_and_name(entry, want):
    assert pdc.carriable(1, entry, _ctx()) == want


def test_1241_fix_files_take_any_kind():
    # A finding's files are not tests: the kind rule is section 1's alone.
    assert pdc.carriable(2, _find(b"scripts/x.sh, docs/a.md"), _ctx()) is None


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


# --- check: the callers' side -------------------------------------------------------

PINNED = b"0123456789abcdef0123456789abcdef01234567"    # TAIL's Pinned head
OTHER = b"f" * 40


def _delta(changes=(), idir=IDIR, carry=(b"1 AC1. Reader",)):
    """A .preship-delta, version 1, as scripts/lib/preship-delta.sh writes one."""
    return (b"preship-delta 1\nfrom " + FROM.encode() + b"\npin " + PIN.encode()
            + b"\nbase " + FROM.encode() + b"\nreport " + b"5" * 64
            + b"\ncarry %d\npaths %d\n" % (len(carry), len(changes))
            + b"".join(line + b"\n" for line in carry) + _nul(changes)
            + b"idir %d\0" % len(idir) + _nul(idir))


def _check(tmp_path, bound, artifact, changes=(), idir=IDIR, tree=TREE, pin_tree=None,
           prefix="", edit=None):
    """Run the check entry as delta-check does; edit(argv, files) may spoil the call."""
    files = {
        "delta": _delta(changes, idir),
        "artifact": artifact,
        "artifact-records": _records(artifact, tmp_path),
        "report": bound,
        "records": _records(bound, tmp_path),
        "from-tree": _nul(tree),
        "pin-tree": _nul(tree if pin_tree is None else pin_tree),
    }
    argv = []
    for name in files:
        argv += ["--" + name, str(tmp_path / name)]
    argv += ["--prefix", prefix]
    if edit is not None:
        edited = edit(argv, files)
        argv = argv if edited is None else edited
    for name, data in files.items():
        if data is not None:
            (tmp_path / name).write_bytes(data)
    return subprocess.run([sys.executable, "-I", str(LIB), "check"] + argv,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def _carry(entry, sha=PINNED, fence=b"````", after=b""):
    """An artifact item that carries the entry from sha."""
    head = entry.split(b"\n", 1)[0]
    return (head + b"\ncarried from " + sha + b"\n" + fence + b"\n" + entry + b"\n"
            + fence + b"\n" + after)


def _block(*lines, mark=b"Batched carried tests:\n", fence=b"```"):
    """The batched run's block, with these lines as the command's output."""
    return (mark + fence + b"\n$ bats tests/a.bats tests/b.bats\n"
            + b"".join(line + b"\n" for line in lines) + fence + b"\n\n")


def _took(c, n, f, m):
    return (0, b"delta carried %d/%d criteria, %d/%d findings\n" % (c, n, f, m))


def _refused(reason):
    return (3, reason.encode() + b"\n")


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
    # them with the issue-directory set mode stored; check reads that stored
    # set from .preship-delta, never a fresh listing, and calls the same
    # carriable(). Each bound item is carried alone by one artifact, and the
    # real check entry accepts exactly the items list printed.
    report = (FIX / "agree.md").read_bytes()
    stored = [b"issue.md", b"mr.md", b"preship.md"]
    listed = _list(tmp_path, report, idir=stored)
    assert (listed.returncode, listed.stdout) == (
        0, b"1 AC1. The post-check runs before the verdict\n"
           b"2 F3. MINOR: the tool printed a stale count\n")
    want = {
        b"AC1. The post-check runs before the verdict": None,
        b"F1. MAJOR: the command skipped the post-check": _idir("commands/preship.md"),
        b"F2. MAJOR: the report was read before it was written": _idir("preship.md"),
        b"F3. MINOR: the tool printed a stale count": None,
    }
    assert _reasons(report, tmp_path, _ctx(idir=stored)) == want
    ran = _block(b"ok 1 the post-check runs before the verdict")
    # preship.md is an issue-directory name whether or not the set lists it:
    # supersede has moved it away when mode runs and the artifact is back when
    # check runs, and both must answer alike.
    fresh = [b"issue.md", b"mr.md"]
    for idir in (stored, fresh):
        assert _list(tmp_path, report, idir=idir).stdout == listed.stdout
        assert _reasons(report, tmp_path, _ctx(idir=idir)) == want
        for item in pdc.read_items(report, _records(report, tmp_path)):
            if item.section == 1:
                artifact, took = _report(ran + _carry(item.entry), b""), _took(1, 1, 0, 0)
            else:
                artifact, took = _report(b"", _carry(item.entry)), _took(0, 0, 1, 1)
            run = _check(tmp_path, report, artifact, idir=idir)
            in_list = b"%d %s\n" % (item.section, item.label) in listed.stdout
            assert (run.returncode == 0) is in_list
            if want[item.label] is None:
                assert (run.returncode, run.stdout) == took
            else:
                assert (run.returncode, run.stdout) == _refused(
                    item.label.decode() + ": " + want[item.label])


@pytest.mark.parametrize("line", [b"  carried from " + SHA,
                                  b"Fixed, carried from the last full run."],
                         ids=["an indented line", "the words inside a line"])
def test_1241_list_and_check_agree_on_a_claim_out_of_form(tmp_path, line):
    # A bound item that claims a carry out of form has no entry: list does not
    # print it, and check takes no excerpt for it, however the artifact quotes it.
    claimed = b"### F1. MAJOR: stale\n" + line + b"\nfix files: scripts/x.sh"
    bound = _report(AC, claimed + b"\n")
    listed = _list(tmp_path, bound)
    assert (listed.returncode, listed.stdout, listed.stderr) == (0, b"1 AC1. Reader\n", b"")
    run = _check(tmp_path, bound, _report(AC, _carry(claimed)))
    assert (run.returncode, run.stdout) == _refused(
        "F1. MAJOR: stale: excerpt is not a whole entry of section 2")


def test_1241_list_skips_what_the_batched_run_cannot_show(tmp_path):
    report = _report(_crit(b"scripts/tool.sh::runs") + b"\n\n### AC2. Second\n"
                     b"tests: tests/b.bats\n", F)
    run = _list(tmp_path, report)
    assert (run.returncode, run.stdout, run.stderr) == (0, b"2 F1. MAJOR: stale\n", b"")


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


# --- check: the rules ---------------------------------------------------------------

BOUND = _report(AC, F)
RAN = _block(b"1..1", b"ok 1 reads")
CARRIED_BOUND = _report(_carried(AC_ENTRY), F)          # its AC1 is carried from SHA
BOTH = _report(AC + b"\n" + _carried(AC_ENTRY), F)      # one entry, plain and carried
TWICE = _report(AC + b"\n" + AC, F)                      # two items with one label
LONG = "F2. MAJOR: the listing was read twice and the second read saw a moved file"
NAMED = b"### AC1. Reader\ntests: tests/a.bats::a.b (c) [d]* + e|f"
NODE = b"tests/test_views.py::TestRead::test_plain[lf-1]"
PY = b"### AC1. Reader\nPASS.\ntests: " + NODE
TWO = b"### AC1. Reader\ntests: tests/a.bats::reads; tests/b.bats::second"
MIXED = b"### AC1. Reader\ntests: tests/a.bats::reads; " + NODE
NO_EXCERPT = "AC1. Reader: no closed excerpt"
NOT_WHOLE = "AC1. Reader: excerpt is not a whole entry of section 1"
NO_BLOCK = "no Batched carried tests block"
NO_LINE = "AC1. Reader: no passing line for tests/a.bats::reads"
NO_NODE = "AC1. Reader: no passing line for " + NODE.decode()


def _with(block, entry=AC_ENTRY):
    """An artifact that carries one criterion below this block."""
    return _report(block + _carry(entry), F)


def _outside(name, artifact, line, **given):
    """A row: the artifact is refused for the claim its line <line> makes."""
    return (name, BOUND, artifact, given,
            _refused("artifact: line %d claims a carry outside an item" % line))


NOTE = b"AC1 carried from the bound report; AC2 re-run.\n"


CHECK_CASES = [
    # accepted, and what the two counts hold
    ("a criterion and a finding carried", BOUND,
     _report(RAN + _carry(AC_ENTRY), _carry(F_ENTRY)), {}, _took(1, 1, 1, 1)),
    ("nothing carried", BOUND, BOUND, {}, _took(0, 1, 0, 1)),
    ("a re-run entry is counted; a heading with no entry is not", BOUND,
     _report(RAN + _carry(AC_ENTRY) + b"\n### AC2. Second\ntests: tests/b.bats::second\n"
             b"\n### AC3. Shown by hand\n- ran it and read the output\n"
             b"\n### Rule 1a. Criteria a required CI check meets\n\n```\n"
             b"$ bash scripts/preship-deferred.sh testproj Issue-7\n"
             b"required checks: (none)\n```\n",
             F + b"\n### What neither report has read\nNothing was left out.\n"),
     {}, _took(1, 2, 0, 1)),
    ("two items with one label, one carried", TWICE,
     _report(RAN + _carry(AC_ENTRY) + b"\n" + AC, F), {}, _took(1, 2, 0, 1)),
    ("two items with one label, both carried", TWICE,
     _report(RAN + _carry(AC_ENTRY) + b"\n" + _carry(AC_ENTRY), F), {}, _took(2, 2, 0, 1)),
    ("text after the excerpt's fence", BOUND,
     _with(RAN).replace(b"````\n\n## 2.", b"````\nStill green at the pin.\n\n## 2."),
     {}, _took(1, 1, 0, 1)),
    ("a CRLF artifact against an LF report", BOUND,
     _report(RAN + _carry(AC_ENTRY), _carry(F_ENTRY)).replace(b"\n", b"\r\n"),
     {}, _took(1, 1, 1, 1)),
    ("a tilde fence around the excerpt", BOUND,
     _report(RAN + _carry(AC_ENTRY, fence=b"~~~"), F), {}, _took(1, 1, 0, 1)),
    ("a finding carried alone needs no block", BOUND,
     _report(AC, _carry(F_ENTRY)), {}, _took(0, 1, 1, 1)),
    ("a carried from line inside a fence is quoted text", BOUND,
     _report(b"### AC1. Reader\n```\ncarried from " + PINNED + b"\n```\n"
             b"tests: tests/a.bats::reads\n", F), {}, _took(0, 1, 0, 1)),
    # rule 2: the artifact
    ("an artifact with no verdict line", BOUND, BOUND.replace(b"Verdict: PASS\n", b""),
     {}, _refused("artifact: no verdict line")),
    ("an artifact with no section 4", BOUND,
     BOUND.replace(b"## 4. Evidence cross-check: PASS\nGreen.\n\n", b""),
     {}, _refused("artifact: missing section 4")),
    ("an artifact with an unclosed fence", BOUND,
     _report(RAN + _carry(AC_ENTRY), b"````\n" + F), {}, _refused("artifact: unclosed fence")),
    ("a carried from suffix on section 1's heading", BOUND,
     _report(RAN + _carry(AC_ENTRY), F).replace(
         b"## 1. Acceptance criteria executed: PASS\n",
         b"## 1. Acceptance criteria executed: PASS (carried from 0123456)\n"),
     {}, _refused("artifact: section 1 heading claims a carry")),
    ("a carried from suffix after section 2's counts", BOUND,
     BOUND.replace(b"## 2. Findings applied and committed: PASS\n",
                   b"## 2. Findings applied and committed: PASS (1 PASS, 0 FAIL)"
                   b" (carried from 0123456)\n"),
     {}, _refused("artifact: section 2 heading claims a carry")),
    ("a carried from suffix on section 3's heading", BOUND,
     BOUND.replace(b"## 3. Push preview: PASS\n",
                   b"## 3. Push preview: PASS (Carried From 0123456)\n"),
     {}, _refused("artifact: section 3 heading claims a carry")),
    ("a count after a section's status claims nothing", BOUND,
     BOUND.replace(b"## 1. Acceptance criteria executed: PASS\n",
                   b"## 1. Acceptance criteria executed: PASS (1 PASS, 0 FAIL)\n"),
     {}, _took(0, 1, 0, 1)),
    ("a non-breaking space in a section heading's suffix", BOUND,
     BOUND.replace(b"## 1. Acceptance criteria executed: PASS\n",
                   b"## 1. Acceptance criteria executed: PASS (carried\xc2\xa0from 0123456)\n"),
     {}, _refused("artifact: section 1 heading claims a carry")),
    # rule 2: a claim outside every item. A report's line 7 is the first line of
    # section 1's text, and BOUND's line 21 is section 4's `Green.`
    _outside("a claim on the line above the item it names",
             _report(b"AC1 carried from 0123456.\n" + AC, F), 7, changes=[b"tests/a.bats"]),
    _outside("a claim above an item with no tests: line",
             _report(b"AC1 carried from the last full run.\n\n### AC1. Reader\nPASS.\n", F),
             7, changes=[b"tests/a.bats"]),
    _outside("a claim in section 4's text", BOUND.replace(b"Green.\n", NOTE), 21,
             changes=[b"tests/a.bats"]),
    _outside("a claim between the batched block and the first item",
             _report(RAN + NOTE + b"\n" + AC, F), 14, changes=[b"tests/a.bats"]),
    _outside("a claim above section 2's items",
             _report(AC, b"F1 carried from 0123456.\n\n" + F), 13, changes=[b"scripts/x.sh"]),
    _outside("a claim in a section 1 with no item",
             _report(b"All criteria carried from 0123456.\n", F), 7,
             changes=[b"tests/a.bats"]),
    _outside("a claim above items that are carried in form",
             _report(RAN + NOTE + b"\n" + _carry(AC_ENTRY), _carry(F_ENTRY)), 14),
    _outside("a claim on the title line",
             BOUND.replace(b"Issue-7\n", b"Issue-7 (carried from 0123456)\n"), 3),
    _outside("a claim below the verdict line",
             BOUND + b"\nEvery criterion was carried from 0123456.\n", 30),
    _outside("a claim in section 5's text, in capitals with a no-break space",
             BOUND.replace(b"Matches.\n", b"ALL CARRIED\xc2\xa0FROM 0123456.\n"), 24),
    _outside("the first of two claims outside an item",
             _report(AC, b"F1 carried from 0123456.\n\n" + F).replace(b"Green.\n", NOTE), 13),
    _outside("the first of two claims in one stretch of text",
             BOUND.replace(b"Green.\n", NOTE).replace(b"Matches.\n", NOTE), 21),
    _outside("a claim outside an item in a CRLF artifact",
             _report(RAN + _carry(AC_ENTRY), _carry(F_ENTRY)).replace(b"Green.\n", NOTE)
             .replace(b"\n", b"\r\n"), 36),
    ("a section heading's claim is named before a line's", BOUND,
     _report(b"AC1 carried from 0123456.\n" + AC, F).replace(
         b"## 3. Push preview: PASS\n", b"## 3. Push preview: PASS (carried from 0123456)\n"),
     {}, _refused("artifact: section 3 heading claims a carry")),
    ("a claim outside an item is named before the model", BOUND,
     BOUND.replace(b"model: fable\n", b"model: sonnet\n").replace(b"Green.\n", NOTE),
     {}, _refused("artifact: line 21 claims a carry outside an item")),
    ("a CRLF artifact with a long block above its carried items", BOUND,
     _report(_block(b"1..1", b"ok 1 reads", *[b"# note %d" % n for n in range(30)])
             + _carry(AC_ENTRY), _carry(F_ENTRY)).replace(b"\n", b"\r\n"),
     {}, _took(1, 1, 1, 1)),
    ("the words in the batched block's fence are test output", BOUND,
     _with(_block(b"1..2", b"ok 1 reads", b"ok 2 carried from the list")),
     {}, _took(1, 1, 0, 1)),
    ("the words in a fence in section 4 are quoted text", BOUND,
     BOUND.replace(b"Green.\n", b"```\n" + NOTE + b"```\n"), {}, _took(0, 1, 0, 1)),
    # rule 3: the model
    ("another model", BOUND, BOUND.replace(b"model: fable\n", b"model: sonnet (per-issue)\n"),
     {}, _refused("model sonnet (per-issue) is not the bound report's fable")),
    # rule 4: the excerpt's form
    ("no fence after the carried from line", BOUND,
     _report(RAN + b"### AC1. Reader\ncarried from " + PINNED
             + b"\ntests: tests/a.bats::reads\n", F), {}, _refused(NO_EXCERPT)),
    ("a fence that starts with another heading", BOUND,
     _with(RAN).replace(b"````\n### AC1. Reader", b"````\n### AC9. Other"),
     {}, _refused(NO_EXCERPT)),
    ("an empty fence", BOUND,
     _report(RAN + b"### AC1. Reader\ncarried from " + PINNED + b"\n````\n````\n", F),
     {}, _refused(NO_EXCERPT)),
    ("a second carried from line", BOUND,
     _report(RAN + _carry(AC_ENTRY, after=b"carried from " + PINNED + b"\n"), F),
     {}, _refused(NO_EXCERPT)),
    ("a carried from line below the item's own text", BOUND,
     _with(RAN).replace(b"\ncarried from", b"\nPASS.\ncarried from", 1),
     {}, _refused(NO_EXCERPT)),
    ("an indented carried from line", BOUND, _report(INDENTED + b"\n", F),
     {}, _refused(NO_EXCERPT)),
    ("an indented carry of a criterion whose test file changed", BOUND,
     _report(_carry(AC_ENTRY).replace(b"\ncarried from", b"\n carried from", 1), F),
     {"changes": [b"tests/a.bats"]}, _refused(NO_EXCERPT)),
    ("an indented carry of a finding whose fix file changed", BOUND,
     _report(AC, _carry(F_ENTRY).replace(b"\ncarried from", b"\n  carried from", 1)),
     {"changes": [b"scripts/x.sh"]}, _refused("F1. MAJOR: stale: no closed excerpt")),
    ("a capitalised carried from line", BOUND,
     _report(_claim(b"Carried from " + PINNED), F), {}, _refused(NO_EXCERPT)),
    ("a bulleted carried from line", BOUND,
     _report(_claim(b"- carried from " + PINNED), F), {}, _refused(NO_EXCERPT)),
    ("a quoted carried from line", BOUND,
     _report(_claim(b"> carried from " + PINNED), F), {}, _refused(NO_EXCERPT)),
    ("a bold carried from line", BOUND,
     _report(_claim(b"**carried from** " + PINNED), F), {}, _refused(NO_EXCERPT)),
    ("the words open a line and name no commit", BOUND,
     _report(_claim(b"carried from the last full run"), F), {}, _refused(NO_EXCERPT)),
    ("a status line that names the commit", BOUND,
     _report(_claim(b"PASS (carried from 0123456)."), F), {}, _refused(NO_EXCERPT)),
    ("a carried from suffix on the item's heading", BOUND,
     _report(b"### AC1. Reader (carried from 0123456)\nPASS.\n"
             b"tests: tests/a.bats::reads\n", F),
     {}, _refused("AC1. Reader (carried from 0123456): no closed excerpt")),
    ("the words in a sentence", BOUND, _report(_claim(SENTENCE), F), {}, _refused(NO_EXCERPT)),
    ("a status line with a colon", BOUND,
     _report(_claim(b"PASS: carried from the last full run"), F),
     {"changes": [b"tests/a.bats"]}, _refused(NO_EXCERPT)),
    ("a status line with a comma", BOUND,
     _report(_claim(b"PASS, carried from the last full run."), F),
     {"changes": [b"tests/a.bats"]}, _refused(NO_EXCERPT)),
    ("a status key", BOUND, _report(_claim(b"Status: carried from previous run"), F),
     {"changes": [b"tests/a.bats"]}, _refused(NO_EXCERPT)),
    ("a status line that names the bound report", BOUND,
     _report(_claim(b"PASS: carried from bound report"), F),
     {"changes": [b"tests/a.bats"]}, _refused(NO_EXCERPT)),
    ("the commit id later on the line", BOUND,
     _report(_claim(b"PASS (carried from the full run at 0123456)."), F),
     {"changes": [b"tests/a.bats"]}, _refused(NO_EXCERPT)),
    ("the words on the item's heading with no commit", BOUND,
     _report(b"### AC1. Reader (carried from last run)\nPASS.\n"
             b"tests: tests/a.bats::reads\n", F),
     {"changes": [b"tests/a.bats"]},
     _refused("AC1. Reader (carried from last run): no closed excerpt")),
    ("a claim with no tests: line", BOUND,
     _report(b"### AC1. Reader\nPASS, carried from the last full run.\n", F),
     {"changes": [b"tests/a.bats"]}, _refused(NO_EXCERPT)),
    ("a numbered line", BOUND, _report(_claim(b"1. Carried from the full run"), F),
     {}, _refused(NO_EXCERPT)),
    ("a non-breaking space between the words", BOUND,
     _report(_claim(b"PASS, carried\xc2\xa0from the last run"), F),
     {}, _refused(NO_EXCERPT)),
    ("the words at the end of a longer word", BOUND,
     _report(_claim(b"It miscarried from 89abcde on."), F), {}, _refused(NO_EXCERPT)),
    ("the words in a re-run test's name", BOUND,
     _report(b"### AC1. Reader\ntests: tests/a.bats::carried from x\n", F),
     {}, _refused(NO_EXCERPT)),
    ("a carried from line with a short SHA", BOUND,
     _report(RAN + _carry(AC_ENTRY, PINNED[:7]), F), {}, _refused(NO_EXCERPT)),
    ("a carried from line with text after the SHA", BOUND,
     _report(RAN + _carry(AC_ENTRY, PINNED + b" (the last full run)"), F),
     {}, _refused(NO_EXCERPT)),
    # rule 5: the excerpt is a whole entry of the bound report's same section
    ("an excerpt trimmed short of its evidence line", BOUND,
     _report(AC, _carry(F_ENTRY.rsplit(b"\n", 1)[0])), {},
     _refused("F1. MAJOR: stale: excerpt is not a whole entry of section 2")),
    ("an excerpt taken from the other section", BOUND, _report(RAN + _carry(F_ENTRY), F),
     {}, _refused("F1. MAJOR: stale: excerpt is not a whole entry of section 1")),
    ("a blank line after the evidence line inside the fence", BOUND,
     _with(RAN, AC_ENTRY + b"\n"), {}, _refused(NOT_WHOLE)),
    ("one changed byte", BOUND, _with(RAN, AC_ENTRY.replace(b"PASS.", b"PASS!")),
     {}, _refused(NOT_WHOLE)),
    ("an item the bound report gives no entry",
     _report(b"### AC1. Reader\n- ran it by hand\n", F),
     _with(RAN, b"### AC1. Reader\n- ran it by hand"), {}, _refused(NOT_WHOLE)),
    # rule 6: the SHA the bound entry stands for
    ("another SHA for a plain entry", BOUND, _report(RAN + _carry(AC_ENTRY, OTHER), F),
     {}, _refused("AC1. Reader: carried from fffffff, not 0123456")),
    ("a carry of a carry keeps the first SHA", CARRIED_BOUND,
     _report(RAN + _carry(AC_ENTRY, SHA), F), {}, _took(1, 1, 0, 1)),
    ("a carry of a carry stamped with the bound report's pinned head", CARRIED_BOUND,
     _report(RAN + _carry(AC_ENTRY, PINNED), F),
     {}, _refused("AC1. Reader: carried from 0123456, not 89abcde")),
    ("an entry held plain and carried, from the pinned head", BOTH,
     _report(RAN + _carry(AC_ENTRY, PINNED), F), {}, _took(1, 1, 0, 1)),
    ("an entry held plain and carried, from the first SHA", BOTH,
     _report(RAN + _carry(AC_ENTRY, SHA), F), {}, _took(1, 1, 0, 1)),
    ("an entry held plain and carried, from a third SHA", BOTH,
     _report(RAN + _carry(AC_ENTRY, OTHER), F),
     {}, _refused("AC1. Reader: carried from fffffff, not 0123456")),
    # rule 7: carriable, on what .preship-delta stored
    ("the stored change list", BOUND, _with(RAN), {"changes": [b"tests/a.bats"]},
     _refused("AC1. Reader: tests/a.bats changed since 1111111")),
    ("the stored issue-directory set", BOUND, _report(AC, _carry(F_ENTRY)),
     {"idir": [b"notes/x.sh"]},
     _refused("F1. MAJOR: stale: mentions the issue-directory file scripts/x.sh")),
    ("the pin listing", BOUND, _report(AC, _carry(F_ENTRY)), {"pin_tree": NO_X},
     _refused("F1. MAJOR: stale: scripts/x.sh is not tracked at 2222222")),
    ("the prefix", BOUND, _report(AC, _carry(F_ENTRY)), {"prefix": "scripts"},
     _refused("F1. MAJOR: stale: scripts/x.sh is in the issue directory")),
    ("a label is cut to 60 characters",
     _report(AC, _find(b"scripts/x.sh", label=LONG.encode()) + b"\n"),
     _report(AC, _carry(_find(b"scripts/x.sh", label=LONG.encode()))),
     {"changes": [b"scripts/x.sh"]},
     _refused(LONG[:60] + ": scripts/x.sh changed since 1111111")),
    ("the rules run in order over all carried items", BOUND,
     _report(RAN + _carry(AC_ENTRY), _carry(F_ENTRY.rsplit(b"\n", 1)[0])),
     {"changes": [b"tests/a.bats"]},
     _refused("F1. MAJOR: stale: excerpt is not a whole entry of section 2")),
    # rule 8: the block
    ("blank lines between the block's line and its fence", BOUND,
     _with(_block(b"ok 1 reads", mark=b"Batched carried tests:\n\n")), {}, _took(1, 1, 0, 1)),
    ("the block's line with trailing blanks", BOUND,
     _with(_block(b"ok 1 reads", mark=b"Batched carried tests: \t\n")), {}, _took(1, 1, 0, 1)),
    ("a tilde fence around the block", BOUND, _with(_block(b"ok 1 reads", fence=b"~~~")),
     {}, _took(1, 1, 0, 1)),
    ("the block below section 1's own prose", BOUND,
     _with(b"Every criterion ran at the pin.\n\n" + RAN), {}, _took(1, 1, 0, 1)),
    ("no block", BOUND, _with(b""), {}, _refused(NO_BLOCK)),
    ("two blocks", BOUND, _with(RAN + RAN), {}, _refused(NO_BLOCK)),
    ("the block after the first item", BOUND, _report(_carry(AC_ENTRY) + b"\n" + RAN, F),
     {}, _refused(NO_BLOCK)),
    ("the block in section 2", BOUND, _report(_carry(AC_ENTRY), RAN + F),
     {}, _refused(NO_BLOCK)),
    ("the block's line with no fence after it", BOUND,
     _with(b"Batched carried tests:\nok 1 reads\n\n"), {}, _refused(NO_BLOCK)),
    ("the block's line inside a fence", BOUND,
     _with(b"```\nBatched carried tests:\n```\n\n```\nok 1 reads\n```\n\n"),
     {}, _refused(NO_BLOCK)),
    ("an indented block line", BOUND,
     _with(_block(b"ok 1 reads", mark=b" Batched carried tests:\n")), {}, _refused(NO_BLOCK)),
    # rule 8: a bats test's lines
    ("the passing line among other tests' lines", BOUND,
     _with(_block(b"1..3", b"ok 1 other", b"ok 2 reads", b"not ok 3 third")),
     {}, _took(1, 1, 0, 1)),
    ("a skipped test", BOUND, _with(_block(b"ok 1 reads # skip no fixture")),
     {}, _refused(NO_LINE)),
    ("a failed test", BOUND, _with(_block(b"not ok 1 reads")), {}, _refused(NO_LINE)),
    ("no line for the test", BOUND, _with(_block(b"ok 1 other")), {}, _refused(NO_LINE)),
    ("a same-named test failing in a second file", BOUND,
     _with(_block(b"ok 1 reads", b"not ok 2 reads")), {}, _refused(NO_LINE)),
    ("a same-named test skipped in a second file", BOUND,
     _with(_block(b"ok 1 reads", b"ok 2 reads # skip")), {}, _refused(NO_LINE)),
    ("a longer name is another test", BOUND, _with(_block(b"ok 1 reads more")),
     {}, _refused(NO_LINE)),
    ("a timing suffix is no plain line", BOUND, _with(_block(b"ok 1 reads in 12ms")),
     {}, _refused(NO_LINE)),
    ("a TODO directive", BOUND, _with(_block(b"ok 1 reads # TODO later")),
     {}, _refused(NO_LINE)),
    ("an ok line with no number", BOUND, _with(_block(b"ok reads")), {}, _refused(NO_LINE)),
    ("an indented ok line", BOUND, _with(_block(b"  ok 1 reads")), {}, _refused(NO_LINE)),
    ("a name is taken literally", _report(NAMED + b"\n", F),
     _with(_block(b"ok 1 a.b (c) [d]* + e|f"), NAMED), {}, _took(1, 1, 0, 1)),
    ("a name is no pattern", _report(NAMED + b"\n", F),
     _with(_block(b"ok 1 aXb (c) [d]* + e|f", b"ok 2 e", b"ok 3 f"), NAMED), {},
     _refused("AC1. Reader: no passing line for tests/a.bats::a.b (c) [d]* + e|f")),
    ("the second test of an entry has no line", _report(TWO + b"\n", F),
     _with(RAN, TWO), {},
     _refused("AC1. Reader: no passing line for tests/b.bats::second")),
    # rule 8: a pytest test's lines
    ("a pytest line with its progress column", _report(PY + b"\n", F),
     _with(_block(NODE + b" PASSED" + b" " * 20 + b"[100%]"), PY), {}, _took(1, 1, 0, 1)),
    ("a bare pytest PASSED line", _report(PY + b"\n", F),
     _with(_block(NODE + b" PASSED"), PY), {}, _took(1, 1, 0, 1)),
    ("a bats and a pytest test in one entry", _report(MIXED + b"\n", F),
     _with(_block(b"ok 1 reads", NODE + b" PASSED [100%]"), MIXED), {}, _took(1, 1, 0, 1)),
    ("a skipped pytest test", _report(PY + b"\n", F),
     _with(_block(NODE + b" SKIPPED (no fixture)"), PY), {}, _refused(NO_NODE)),
    ("a failed pytest test", _report(PY + b"\n", F),
     _with(_block(NODE + b" FAILED [100%]"), PY), {}, _refused(NO_NODE)),
    ("a pytest test that passed and then errored", _report(PY + b"\n", F),
     _with(_block(NODE + b" PASSED [ 50%]", NODE + b" ERROR [100%]"), PY),
     {}, _refused(NO_NODE)),
    ("an expected failure is no pass", _report(PY + b"\n", F),
     _with(_block(NODE + b" XFAIL"), PY), {}, _refused(NO_NODE)),
    ("another parameter of the pytest test", _report(PY + b"\n", F),
     _with(_block(NODE.replace(b"lf-1", b"lf-2") + b" PASSED"), PY), {}, _refused(NO_NODE)),
    ("a line that names the pytest test last", _report(PY + b"\n", F),
     _with(_block(b"PASSED " + NODE, b"[gw0] [100%] PASSED " + NODE), PY),
     {}, _refused(NO_NODE)),
    ("a bats line does not show a pytest test", _report(PY + b"\n", F),
     _with(_block(b"ok 1 TestRead::test_plain[lf-1]"), PY), {}, _refused(NO_NODE)),
]


@pytest.mark.parametrize("bound,artifact,given,want", [c[1:] for c in CHECK_CASES],
                         ids=[c[0] for c in CHECK_CASES])
def test_1241_check(tmp_path, bound, artifact, given, want):
    run = _check(tmp_path, bound, artifact, **given)
    assert (run.returncode, run.stdout) == want
    assert run.stderr == b""


def test_1241_check_case_ids_are_unique():
    # A repeated id would hide a row from a -k run.
    ids = [c[0] for c in CHECK_CASES]
    assert len(ids) == len(set(ids))


def test_1241_read_delta():
    # The lists are NUL-ended: a path may hold a space, a newline, or the text
    # of the idir line itself.
    changes = [b"a b", b"c\nd", b"idir 9"]
    delta = pdc.read_delta(_delta(changes, [b"mr.md", b"analysis/x y.md"],
                                  [b"1 AC1. Reader", b"2 F1. MAJOR: stale"]))
    assert (delta.from_sha, delta.pin_sha) == (FROM.encode(), PIN.encode())
    assert delta.carry == [b"1 AC1. Reader", b"2 F1. MAJOR: stale"]
    assert delta.changes == changes
    assert delta.idir == [b"mr.md", b"analysis/x y.md"]
    empty = pdc.read_delta(_delta((), (), ()))
    assert (empty.carry, empty.changes, empty.idir) == ([], [], [])


CHECK_USAGE = b"       preship-delta-check.py check --delta <file> --artifact <file>"
NOT_V1 = b"preship-delta-check: ValueError: .preship-delta is not version 1"
BAD_LISTS = b"preship-delta-check: ValueError: .preship-delta's lists do not match its counts"
BAD_CHECK_CASES = [
    ("no arguments", lambda argv, files: [], CHECK_USAGE),
    ("a missing option", _drop("prefix"), CHECK_USAGE),
    ("an unknown option", lambda argv, files: argv + ["--why", "1"], CHECK_USAGE),
    ("another version of the file",
     _data("delta", _delta().replace(b"preship-delta 1", b"preship-delta 2")), NOT_V1),
    ("a short commit", _data("delta", _delta().replace(FROM.encode(), b"1111111", 1)),
     b"preship-delta-check: ValueError: .preship-delta's from line names no commit"),
    ("fewer paths than the file counts",
     _data("delta", _delta([b"a", b"b"]).replace(b"paths 2", b"paths 3")), BAD_LISTS),
    ("more carry lines than the file counts",
     _data("delta", _delta().replace(b"carry 1\n", b"carry 0\n")), BAD_LISTS),
    ("a count that is no number", _data("delta", _delta().replace(b"paths 0", b"paths x")),
     b"preship-delta-check: ValueError: .preship-delta's paths line holds no count"),
    ("a list that is not NUL-ended", _data("delta", _delta()[:-1]), BAD_LISTS),
    ("bytes after the last list", _data("delta", _delta() + b"x\0"), BAD_LISTS),
    ("no idir list", _data("delta", _delta().split(b"idir ")[0]), BAD_LISTS),
    ("a file cut inside its header", _data("delta", _delta().split(b"carry ")[0]), NOT_V1),
    ("a listing that is not NUL-terminated", _data("pin-tree", b"\n".join(TREE) + b"\n"),
     b"preship-delta-check: ValueError: --pin-tree is not a NUL-terminated list"),
    ("an artifact that cannot be read", _data("artifact", None),
     b"preship-delta-check: FileNotFoundError: "),
    ("records with no verdict line", _data("artifact-records", b"item 1 5 40 AC1. Reader\n"),
     b"preship-delta-check: ValueError: the records hold no verdict line"),
    ("bound records of another report",
     _data("records", b"verdict pass\nmodel fable\nitem 1 5 40 AC1. Reader\n"),
     b"preship-delta-check: ValueError: the records do not describe this report"),
]


@pytest.mark.parametrize("edit,said", [c[1:] for c in BAD_CHECK_CASES],
                         ids=[c[0] for c in BAD_CHECK_CASES])
def test_1241_check_bad_input(tmp_path, edit, said):
    # Exit 2 and nothing on stdout: delta-check reads that as "could not check".
    # The stderr line tells a usage error from a file the entry could not take.
    run = _check(tmp_path, BOUND, _report(RAN + _carry(AC_ENTRY), F), edit=edit)
    assert (run.returncode, run.stdout) == (2, b"")
    assert said in run.stderr
