"""#1414: the report of /devagent:devdoc-commit, scripts/lib/devdoc_report.py. The script
that feeds it #1388's records is tested in tests/devdoc-commit.bats."""

import importlib.util
import json
import os
import subprocess
import sys
import threading
from pathlib import Path

import pytest

LIB = Path(__file__).resolve().parent.parent / "scripts" / "lib"
READER = LIB / "devdoc_report.py"
BEGIN = {"v": 1, "type": "begin", "action": "devdoc-commit", "mode": "commit",
         "quiet": 90}
LISTING = dict(BEGIN, mode="list")
CUT = "  failed: the run stopped before it said that it had finished"
MAY = "; some items may have been committed"


def _holds():
    spec = importlib.util.spec_from_file_location("dc", LIB / "devdoc_commit.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return sorted(module.HOLDS)


def _item(name, state="held", age=7200, holds=(), **more):
    return dict({"v": 1, "type": "item", "name": name, "state": state, "age": age,
                 "holds": [{"why": w, "text": t} for w, t in holds]}, **more)


def _end(result="done"):
    return {"v": 1, "type": "end", "result": result, "items": 0}


def _raw(data, *args):
    return subprocess.run([sys.executable, "-I", str(READER), *args], input=data,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)


def _run(*records, mode="commit", machine="local", status=0):
    data = b"".join(r if isinstance(r, bytes) else json.dumps(r).encode() + b"\n"
                    for r in records)
    got = _raw(data, "records", mode, machine)
    assert got.stderr == b""
    assert got.returncode == status, got.stdout
    return got.stdout.decode("utf-8").splitlines()


def test_the_issue_sample():
    got = _run(BEGIN, _item("gantry/Issue-338", "committed"),
               _item("devagent/Issue-1105", age=420,
                     holds=[("busy", "changed 7 min ago")]), _end(), machine="skullforge")
    assert got == [
        "devdoc-commit (quiet for 90 min)",
        "  skullforge   committed  gantry/Issue-338",
        "               held       devagent/Issue-1105   changed 7 min ago",
        "  done: 1 committed, 1 still being edited"]


def test_listing_row():
    future = "changed at a time in the future"
    got = _run(LISTING, _item("a/1", "quiet", flight=False),
               _item("a/2", age=60, flight=True,
                     holds=[("busy", "changed 1 min ago"), ("large", "big is large")]),
               _item("a/3", age=0, flight=False, holds=[("busy", future)]),
               _item("a/4", age=None, flight=False,
                     holds=[("unreadable", "cannot read x")]),
               _end(), mode="list")
    assert got == [
        "devdoc-commit listing (quiet for 90 min)",
        "  local   quiet      a/1   changed 2 h ago",
        "          held       a/2   changed 1 min ago; big is large; in flight",
        "          held       a/3   " + future,
        "          held       a/4   age unknown; cannot read x",
        "  done: 1 quiet, 1 held, 2 still being edited"]


def test_every_hold_is_printed_and_counted():
    kinds = _holds()
    items = [_item("a/" + k, holds=[(k, "text of " + k)]) for k in kinds]
    got = _run(BEGIN, *items, _end())
    for kind, row in zip(kinds, got[1:]):
        assert row.endswith("a/%s   text of %s" % (kind, kind))
    counts = [int(part.split()[0]) for part in got[-1].split(": ")[1].split(", ")]
    assert sum(counts) == len(kinds)
    assert got[-1] == ("  done: %d held, 1 still being edited, 1 switched off"
                       % (len(kinds) - 2))


def test_notes():
    notes = [dict(v=1, type="note", why=w, name="/r/" + w, text="about " + w)
             for w in ("off", "bad-repo", "unseen", "later")]
    got = _run(BEGIN, *notes, _end("incomplete"), status=3)
    assert got[1:] == [
        "  local   left out   /r/off   about off",
        "          not read   /r/bad-repo   about bad-repo",
        "          not read   /r/unseen   about unseen",
        "          note       /r/later   about later",
        "  incomplete: 3 not read"]


@pytest.mark.parametrize("last, status, line", [
    (_end("done"), 0, "  done: 1 committed"),
    (_end("incomplete"), 3, "  incomplete: 1 committed"),
    ({"v": 1, "type": "failed", "why": "crash", "text": "it broke"}, 4,
     "  failed: it broke"),
])
def test_last_line_and_status_agree(last, status, line):
    got = _run(BEGIN, _item("a/1", "committed"), last, status=status)
    assert got[-1] == line
    assert len(got) == 3


def test_failed_before_begin():
    got = _run({"v": 1, "type": "failed", "why": "config", "text": "no config"}, status=4)
    assert got == ["devdoc-commit", "  failed: no config"]


def test_nothing_to_commit():
    assert _run(BEGIN, _end())[1:] == ["  done: nothing to commit"]


@pytest.mark.parametrize("bad", [
    b"", b'{"v":1,"type":"it', b"oops\n", b"null\n", b"[1]\n", b'"x"\n', b"\xff\xfe\n",
    b'{"v":2,"type":"end","result":"done"}\n', b'{"v":1,"type":"end","result":"odd"}\n',
    b'{"v":1,"type":"end"}\n',
    b'{"v":1,"type":"item","name":"a/2","state":"held","age":1}\n',
    b'{"v":1,"type":"item","name":5,"state":"held","age":1,"holds":[]}\n',
    b"[" * 200000 + b"\n",
], ids=["nothing", "torn", "text", "null", "list", "string", "not-utf8", "version-2",
        "odd-result", "no-result", "no-holds", "number-name", "deep"])
@pytest.mark.parametrize("mode, clause", [("commit", MAY), ("list", "")])
def test_cut_off(bad, mode, clause):
    row = _item("a/1", "committed" if mode == "commit" else "quiet")
    got = _run(dict(BEGIN, mode=mode), row, bad, mode=mode, status=4)
    assert len(got) == 3
    assert "a/1" in got[1]
    assert got[-1] == CUT + clause


@pytest.mark.parametrize("mode, clause", [("commit", MAY), ("list", "")])
def test_cut_off_before_begin(mode, clause):
    assert _run(mode=mode, status=4) == ["devdoc-commit", CUT + clause]


def test_unknown_fields_types_and_holds_are_ignored():
    got = _run(dict(BEGIN, more=1), {"v": 1, "type": "progress", "n": 3},
               _item("a/1", holds=[("newer", "a new reason")], extra=[1]),
               dict(_end("incomplete"), more={}), status=3)
    assert got[1:] == ["  local   held       a/1   a new reason", "  incomplete: 1 held"]


def test_control_characters():
    bad = "a\x1b[1m\nb\u202ec\ud83d"
    want = "a?[1m?b?c?"
    got = _run(BEGIN, _item(bad, holds=[("large", bad)]),
               {"v": 1, "type": "failed", "why": "x", "text": bad}, status=4)
    assert got[1:] == ["  local   held       %s   %s" % (want, want), "  failed: " + want]


def test_refused():
    got = _raw("no \x1b caf\u00e9\nx".encode(), "refused")
    assert got.stdout.decode("utf-8") == "devdoc-commit\n  failed: no ? caf\u00e9?x\n"
    assert got.returncode == 4


def _start(**more):
    argv = [sys.executable, "-I", str(READER), "records", "commit", "local"]
    return subprocess.Popen(argv, stdin=subprocess.PIPE, stderr=subprocess.PIPE, **more)


def _send(proc, *records):
    for record in records:
        proc.stdin.write(json.dumps(record).encode() + b"\n")
    proc.stdin.flush()


def test_each_line_is_flushed():
    proc = _start(stdout=subprocess.PIPE)
    timer = threading.Timer(60, proc.kill)      # a line held back would block for ever
    timer.start()
    try:
        _send(proc, BEGIN, _item("a/1", "committed"))
        assert b"quiet for 90" in proc.stdout.readline()
        assert b"a/1" in proc.stdout.readline()
        assert proc.poll() is None
    finally:
        timer.cancel()
        proc.kill()
        proc.communicate()


def test_nothing_after_the_end_is_read():
    assert _run(BEGIN, _end(), b"oops\n")[1:] == ["  done: nothing to commit"]


def test_unwritable_stdout():
    read, write = os.pipe()
    os.close(read)
    proc = _start(stdout=write)
    os.close(write)
    _, err = proc.communicate(json.dumps(BEGIN).encode() + b"\n", timeout=60)
    assert proc.returncode not in (0, 3, 4)
    assert err == b""


def test_output_is_lf_only():
    got = _raw(json.dumps(BEGIN).encode() + b"\n" + json.dumps(_end()).encode() + b"\n",
               "records", "commit", "local")
    assert b"\r" not in got.stdout
    assert got.stdout.count(b"\n") == 2
