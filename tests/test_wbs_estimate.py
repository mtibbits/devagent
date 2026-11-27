"""Tests for scripts/lib/wbs-estimate.py (#754): the ownership record, the
reconcile and write rules, and the write path."""
import importlib.util
import os
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


we = _load("wbs_estimate", REPO / "scripts" / "lib" / "wbs-estimate.py")
wbs_bytes = _load("wbs_bytes_e", REPO / "tests" / "helpers" / "wbs_bytes.py")

HEADER = '{"devagent_wbs_ownership": 1}\n'
EXAMPLE = (
    HEADER
    + '{"issue": "Issue-754", "key": "est", "value": "4-6h", "src": "confirmed"}\n'
    + '{"path": ["Performance overhaul", "Write docs"], "key": "tok", "value": "1-3M", "src": "derived"}\n'
)


# --- Task 3: the ownership record ----------------------------------------------

def test_record_round_trip(tmp_path):
    wbs = tmp_path / "WBS.md"
    rp = Path(we.record_path(wbs))
    assert rp == tmp_path / "WBS-ownership.jsonl"
    rec = we.load_record(rp)
    assert rec.status == "absent"
    # added out of order, written sorted
    rec.set(("path", ("Performance overhaul", "Write docs")), "tok", "1-3M", "derived")
    rec.set(("issue", "Issue-754"), "est", "4-6h", "confirmed")
    assert rec.dirty
    rec.save()
    assert rp.read_bytes() == EXAMPLE.encode("utf-8")
    again = we.load_record(rp)
    assert again.status == "ok" and again.why is None
    assert again.get(("issue", "Issue-754"), "est") == ("4-6h", "confirmed")
    assert again.get(("path", ("Performance overhaul", "Write docs")), "tok") == ("1-3M", "derived")
    assert again.get(("issue", "Issue-754"), "tok") is None
    assert not again.dirty
    again.drop(("issue", "Issue-754"), "est")
    again.drop(("path", ("Performance overhaul", "Write docs")), "tok")
    again.save()
    assert rp.read_bytes() == HEADER.encode("utf-8")


def test_record_absent_is_empty(tmp_path):
    rp = tmp_path / we.RECORD_NAME
    rec = we.load_record(rp)
    assert rec.status == "absent"
    assert rec.entries == {}
    rec.save()  # not dirty: writes nothing
    assert not rp.exists()


def test_record_reads_crlf(tmp_path):
    rp = tmp_path / we.RECORD_NAME
    rp.write_bytes(EXAMPLE.replace("\n", "\r\n").encode("utf-8"))
    rec = we.load_record(rp)
    assert rec.status == "ok"
    assert rec.get(("issue", "Issue-754"), "est") == ("4-6h", "confirmed")


def test_record_save_goes_through_write_document(tmp_path, monkeypatch):
    rp = tmp_path / we.RECORD_NAME
    calls = []
    monkeypatch.setattr(we.wbs_parser, "write_document",
                        lambda path, text, **kw: calls.append((str(path), text)))
    rec = we.load_record(rp)
    rec.set(("issue", "Issue-1"), "est", "1h", "confirmed")
    rec.save()
    assert calls == [(str(rp), HEADER + '{"issue": "Issue-1", "key": "est", "value": "1h", "src": "confirmed"}\n')]


def test_record_open_error_is_unreadable(tmp_path):
    rp = tmp_path / we.RECORD_NAME
    rp.mkdir()
    rec = we.load_record(rp)
    assert rec.status == "unreadable" and rec.why
    with pytest.raises(RuntimeError):
        rec.save()


@pytest.mark.skipif(os.name == "nt" or (hasattr(os, "geteuid") and os.geteuid() == 0),
                    reason="mode 000 does not refuse root or Windows")
def test_record_mode_000_is_unreadable(tmp_path):
    rp = tmp_path / we.RECORD_NAME
    rp.write_bytes(HEADER.encode("utf-8"))
    rp.chmod(0)
    try:
        rec = we.load_record(rp)
        assert rec.status == "unreadable" and rec.why
    finally:
        rp.chmod(0o644)


@pytest.mark.skipif(os.name == "nt", reason="symlinks need privileges on Windows")
def test_record_path_beside_symlink(tmp_path):
    real = tmp_path / "real"
    real.mkdir()
    (real / "WBS.md").write_text("# t\n", encoding="utf-8")
    link_dir = tmp_path / "devdoc"
    link_dir.mkdir()
    (link_dir / "WBS.md").symlink_to(real / "WBS.md")
    assert Path(we.record_path(link_dir / "WBS.md")) == link_dir / we.RECORD_NAME


E = '{"issue": "Issue-1", "key": "est", "value": "1h", "src": "confirmed"}'
UNREADABLE = {
    "not utf-8": b'{"devagent_wbs_ownership": 1}\n\xff\xfe\n',
    "not json": (HEADER + "nope\n").encode(),
    "duplicate json key": (HEADER + '{"issue": "Issue-1", "issue": "Issue-2", "key": "est", "value": "1h", "src": "confirmed"}\n').encode(),
    "conflict markers": (HEADER + "<<<<<<< HEAD\n" + E + "\n=======\n>>>>>>> x\n").encode(),
    "truncated last line": (HEADER + E[:30]).encode(),
    "null line": (HEADER + "null\n").encode(),
    "list line": (HEADER + "[]\n").encode(),
    "no header": (E + "\n").encode(),
    "empty file": b"",
    "header version 2": b'{"devagent_wbs_ownership": 2}\n',
    "header true": b'{"devagent_wbs_ownership": true}\n',
    "deep nesting": (HEADER + "[" * 100000 + "]" * 100000 + "\n").encode(),
    "extra entry key": (HEADER + '{"issue": "Issue-1", "key": "est", "value": "1h", "src": "confirmed", "x": 1}\n').encode(),
    "missing entry key": (HEADER + '{"issue": "Issue-1", "key": "est", "value": "1h"}\n').encode(),
    "issue and path": (HEADER + '{"issue": "Issue-1", "path": ["a"], "key": "est", "value": "1h", "src": "confirmed"}\n').encode(),
    "empty issue": (HEADER + '{"issue": "", "key": "est", "value": "1h", "src": "confirmed"}\n').encode(),
    "issue not a string": (HEADER + '{"issue": 7, "key": "est", "value": "1h", "src": "confirmed"}\n').encode(),
    "empty value": (HEADER + '{"issue": "Issue-1", "key": "est", "value": "", "src": "confirmed"}\n').encode(),
    "value not a string": (HEADER + '{"issue": "Issue-1", "key": "est", "value": 1, "src": "confirmed"}\n').encode(),
    "empty path": (HEADER + '{"path": [], "key": "est", "value": "1h", "src": "confirmed"}\n').encode(),
    "path with empty text": (HEADER + '{"path": ["a", ""], "key": "est", "value": "1h", "src": "confirmed"}\n').encode(),
    "path not a list": (HEADER + '{"path": "a", "key": "est", "value": "1h", "src": "confirmed"}\n').encode(),
    "bad key": (HEADER + '{"issue": "Issue-1", "key": "cost", "value": "1h", "src": "confirmed"}\n').encode(),
    "bad src": (HEADER + '{"issue": "Issue-1", "key": "est", "value": "1h", "src": "edited"}\n').encode(),
    "two entries one identity": (HEADER + E + "\n" + E.replace('"1h"', '"2h"') + "\n").encode(),
}


@pytest.mark.parametrize("name", sorted(UNREADABLE))
def test_record_unreadable(tmp_path, name):
    rp = tmp_path / we.RECORD_NAME
    data = UNREADABLE[name]
    rp.write_bytes(data)
    rec = we.load_record(rp)
    assert rec.status == "unreadable", name
    assert rec.why
    with pytest.raises(RuntimeError):
        rec.save()
    assert rp.read_bytes() == data
