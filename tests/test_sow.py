"""Tests for #953's statement of work (scripts/lib/sow.py): normalization,
the widening and signature-statement recognizers, and the canonical JSON
document and its sha256, a stored contract (`sow_hash`).

This file stays ASCII: every non-ASCII character is built with chr(0xXXXX)
or written as bytes with \\x escapes, never typed.
"""
import hashlib
import importlib.util
import json
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
SOW = REPO / "scripts" / "lib" / "sow.py"


def _load():
    spec = importlib.util.spec_from_file_location("sow", str(SOW))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@pytest.fixture(scope="module")
def sow():
    return _load()


def _cli(*args):
    return subprocess.run([sys.executable, "-I", "-X", "utf8", str(SOW)] + [str(a) for a in args],
                          capture_output=True, check=False)


def _write(path, data):
    path.write_bytes(data)
    return path


def _sha(b):
    return hashlib.sha256(b).hexdigest()


# ---- the known answer -------------------------------------------------------

KAT_KEY = "github:github.com/acme/widgets#7"
KAT_TITLE = b' Fix the "widget"\t'
KAT_BODY = b"\xef\xbb\xbfLine one\twith tab  \r\ncaf\xc3\xa9 \\ path\r\n\r\n"
KAT_COMMENTS = ((b"20", b"second\n"), (b"100", b"first \r\n"))
KAT_BYTES = (
    b'{"body":"Line one\\twith tab\\ncaf\xc3\xa9 \\\\ path",'
    b'"comments":[{"id":"100","sha256":"a7937b64b8caa58f03721bb6bacf5c78cb235febe0e70b1b84cd99541461a08e"},'
    b'{"id":"20","sha256":"16367aacb67a4a017c8da8ab95682ccb390863780f7114dda0a0e0c55644c7c4"}],'
    b'"key":"github:github.com/acme/widgets#7","title":"Fix the \\"widget\\""}'
)
KAT_SHA = "f94bfa489b70ed54bcd4c43e292cebb28c359c0b645572d88a29b104a38277d6"


def _kat_comments():
    return [{"id": i.decode("utf-8"), "body": b.decode("utf-8")} for i, b in KAT_COMMENTS]


def _canon(sow, title="T", body="B", comments=(), key=KAT_KEY):
    return sow.canonical(key, title, body, list(comments))


def test_kat_canonical_bytes_and_sha256(sow, tmp_path):
    assert len(KAT_BYTES) == 304
    assert _sha(KAT_BYTES) == KAT_SHA
    got = sow.canonical(KAT_KEY, KAT_TITLE.decode("utf-8"), KAT_BODY.decode("utf-8"), _kat_comments())
    assert got == KAT_BYTES
    assert sow.sow_hash(KAT_KEY, KAT_TITLE.decode("utf-8"), KAT_BODY.decode("utf-8"),
                        _kat_comments()) == KAT_SHA
    # The same document through the CLI, its inputs as JSON files.
    fields = _write(tmp_path / "fields.json", json.dumps(
        {"title": KAT_TITLE.decode("utf-8"), "body": KAT_BODY.decode("utf-8"),
         "state": "open", "author": "@alice", "labels": [], "url": "", "createdAt": ""}).encode("ascii"))
    comments = _write(tmp_path / "comments.json", json.dumps(
        {"total": 2, "granted": [], "trusted": _kat_comments(), "meta": []}).encode("ascii"))
    r = _cli("canon", KAT_KEY, fields, comments)
    assert (r.returncode, r.stdout, r.stderr) == (0, KAT_BYTES, b"")
    r = _cli("hash", KAT_KEY, fields, comments)
    assert (r.returncode, r.stdout, r.stderr) == (0, KAT_SHA.encode("ascii") + b"\n", b"")


# ---- normalization ------------------------------------------------------------

def test_hash_stable_across_crlf_bom_trailing_space_and_lf(sow):
    base = _canon(sow, "Title", "a\nb\n\nc", [{"id": "1", "body": "x\ny"}])
    variants = [
        ("Title", "a\r\nb\r\n\r\nc", "x\r\ny"),          # CRLF
        ("Title", "a\rb\r\rc", "x\ry"),                   # lone CR
        ("Title", chr(0xFEFF) + "a\nb\n\nc", chr(0xFEFF) + "x\ny"),  # BOM
        ("Title", "a \t\nb\t\n  \nc  ", "x \ny\t"),       # trailing space and tab
        ("Title", "a\nb\n\nc\n\n\n", "x\ny\n"),           # trailing LFs
        (chr(0xFEFF) + " Title\t\n", "a\r\nb \r\n\t\r\nc\r\n", "x\t\r\ny \r\n\r\n"),
    ]
    for title, body, cbody in variants:
        assert _canon(sow, title, body, [{"id": "1", "body": cbody}]) == base, (title, body, cbody)


def test_normalize_rules(sow):
    assert sow.normalize("") == ""
    assert sow.normalize(chr(0xFEFF) * 2 + "x") == chr(0xFEFF) + "x"   # one BOM only
    assert sow.normalize("x" + chr(0xFEFF)) == "x" + chr(0xFEFF)       # leading only
    assert sow.normalize("a\r\r\nb") == "a\n\nb"                         # CR, then CRLF
    assert sow.normalize("  lead\n") == "  lead"                          # leading space kept
    assert sow.normalize("a" + chr(0xA0) + "\n") == "a" + chr(0xA0)     # only SP and TAB stripped
    assert sow.normalize("a\x0c \n") == "a\x0c"                          # form feed is not stripped
    assert sow.normalize("\n\nx\n") == "\n\nx"                            # leading LFs kept in a body
    assert sow.normalize(" \t\n x \t\n", title=True) == "x"
    assert sow.normalize_bytes(b"\xef\xbb\xbfa \r\n") == b"a"


def test_title_strips_leading_and_trailing_space_tab_lf(sow):
    for raw in ("Fix it", " Fix it", "\tFix it", "\nFix it", " \t\n Fix it \t\n ",
                "Fix it\n", "Fix it\r\n", "\r\n\tFix it\t"):
        assert sow.normalize(raw, title=True) == "Fix it", repr(raw)
        assert _canon(sow, title=raw) == _canon(sow, title="Fix it"), repr(raw)
    # Inner whitespace stays, and a body keeps its leading whitespace.
    assert sow.normalize(" a \t b ", title=True) == "a \t b"
    assert sow.normalize(" a", title=False) == " a"
    assert _canon(sow, body=" B") != _canon(sow, body="B")


# ---- the hash -----------------------------------------------------------------

def test_hash_moves_on_title_body_comment_edit_new_comment(sow):
    c1 = {"id": "1", "body": "one"}
    base = _canon(sow, "T", "B", [c1])
    moved = [
        _canon(sow, "T2", "B", [c1]),                                  # title edit
        _canon(sow, "T", "B2", [c1]),                                  # body edit
        _canon(sow, "T", "B", [{"id": "1", "body": "one!"}]),         # comment edit
        _canon(sow, "T", "B", [c1, {"id": "2", "body": "two"}]),      # new comment
        _canon(sow, "T", "B", []),                                     # comment gone
        _canon(sow, "T", "B", [{"id": "9", "body": "one"}]),          # same body, other id
        _canon(sow, "T", "B", [c1], key="github:github.com/acme/widgets#8"),
    ]
    assert len({base, *moved}) == len(moved) + 1


def test_hash_ignores_comment_order_and_sorts_ids_as_strings(sow):
    a = {"id": "20", "body": "a"}
    b = {"id": "100", "body": "b"}
    c = {"id": "3", "body": "c"}
    first = _canon(sow, comments=[a, b, c])
    for order in ([b, a, c], [c, b, a], [a, c, b]):
        assert _canon(sow, comments=order) == first
    doc = json.loads(first.decode("utf-8"))
    assert [x["id"] for x in doc["comments"]] == ["100", "20", "3"]
    assert doc["comments"][0] == {"id": "100", "sha256": _sha(b"b")}
    # The sha256 is of the normalized body's UTF-8 bytes.
    one = json.loads(_canon(sow, comments=[{"id": "1", "body": "caf" + chr(0xE9) + " \r\n"}]))
    assert one["comments"][0]["sha256"] == _sha(b"caf\xc3\xa9")


def test_duplicate_comment_id_is_refused(sow):
    with pytest.raises(ValueError):
        _canon(sow, comments=[{"id": "1", "body": "a"}, {"id": "1", "body": "b"}])


def test_escaping(sow):
    cases = [
        ('"', b'\\"'),
        ("\\", b"\\\\"),
        ("\b", b"\\b"),
        ("\t", b"\\t"),
        ("\n", b"\\n"),
        ("\f", b"\\f"),
        ("\r", b"\\r"),
        ("\x00", b"\\u0000"),
        ("\x01", b"\\u0001"),
        ("\x0b", b"\\u000b"),
        ("\x1b", b"\\u001b"),
        ("\x1f", b"\\u001f"),
        ("\x7f", b"\x7f"),
        ("/", b"/"),
        (chr(0xE9), b"\xc3\xa9"),
        (chr(0x2028), b"\xe2\x80\xa8"),
        (chr(0x1F600), b"\xf0\x9f\x98\x80"),
    ]
    for ch, want in cases:
        # The key is not normalized, so every string escape reaches the document.
        got = _canon(sow, key="k" + ch + "k")
        assert b'"key":"k' + want + b'k",' in got, repr(ch)
    # A body and a title keep every character normalization leaves.
    keep = "\b\t\f\x01\x1f\x7f/" + chr(0xE9) + '"\\'
    got = _canon(sow, title="t" + keep + "t", body="b" + keep + "\nb")
    assert got.startswith(b'{"body":"b\\b\\t\\f\\u0001\\u001f\x7f/\xc3\xa9\\"\\\\\\nb",')
    assert got.endswith(b'"title":"t\\b\\t\\f\\u0001\\u001f\x7f/\xc3\xa9\\"\\\\t"}')
    # No insignificant whitespace, and keys sorted at both levels.
    doc = _canon(sow, comments=[{"id": "1", "body": "x"}])
    assert doc == (b'{"body":"B","comments":[{"id":"1","sha256":"' + _sha(b"x").encode("ascii")
                   + b'"}],"key":"' + KAT_KEY.encode("ascii") + b'","title":"T"}')


def test_lone_surrogate_is_exit_3(sow, tmp_path):
    with pytest.raises(ValueError):
        _canon(sow, body="a" + chr(0xD800))
    good_fields = json.dumps({"title": "T", "body": "B"}).encode("ascii")
    good_comments = b'{"trusted":[]}'
    cases = [
        (b'{"title":"T\\ud800","body":"B"}', good_comments),
        (b'{"title":"T","body":"\\udfff"}', good_comments),
        (good_fields, b'{"trusted":[{"id":"1","body":"x\\ud800"}]}'),
        (good_fields, b'{"trusted":[{"id":"\\ud800","body":"x"}]}'),
        (b'{"title":"T\xed\xa0\x80","body":"B"}', good_comments),   # surrogate as UTF-8 bytes
    ]
    for n, (fields, comments) in enumerate(cases):
        f = _write(tmp_path / ("f%d.json" % n), fields)
        c = _write(tmp_path / ("c%d.json" % n), comments)
        for verb in ("canon", "hash"):
            r = _cli(verb, KAT_KEY, f, c)
            assert (r.returncode, r.stdout) == (3, b""), (n, verb, r.stderr)
    bad = _write(tmp_path / "bad.txt", b"a\xed\xa0\x80b")
    for args in (("normalize", bad), ("normalize", "--title", bad), ("kind", bad)):
        r = _cli(*args)
        assert (r.returncode, r.stdout) == (3, b""), args
    # A paired surrogate escape is one code point, and runs.
    f = _write(tmp_path / "pair.json", b'{"title":"\\ud83d\\ude00","body":"B"}')
    c = _write(tmp_path / "pairc.json", good_comments)
    r = _cli("canon", KAT_KEY, f, c)
    assert r.returncode == 0 and b'"title":"\xf0\x9f\x98\x80"' in r.stdout


# ---- the recognizers ------------------------------------------------------------

def test_widening(sow):
    for body in ("devagent-scope: +docs/**", "\n\ndevagent-scope: +docs/**",
                 "\r\n  \r\n\t\r\ndevagent-scope: +docs/**\nmore",
                 chr(0xFEFF) + "devagent-scope: +docs/**", "devagent-scope:"):
        assert sow.comment_kind(body) == "widening", repr(body)
    for body in ("Devagent-scope: x", " devagent-scope: x", "\tdevagent-scope: x",
                 "devagent-scope x", "text\ndevagent-scope: x", "", "\n \n",
                 chr(0xA0) + "devagent-scope: x"):
        assert sow.comment_kind(body) == "plain", repr(body)


def test_statement(sow):
    for body in ("```\ndevagent-sig v1 abc\n```", "{noformat}\ndevagent-release v1 xyz\n{noformat}",
                 "\n\n```\r\ndevagent-sig v1\r\n```", "```  \ndevagent-release v1",
                 "{noformat}\ndevagent-sig v1", "```\ndevagent-sig v10"):
        assert sow.comment_kind(body) == "signature", repr(body)
    for body in ("```\n devagent-sig v1", "```\nDevagent-sig v1", "```text\ndevagent-sig v1",
                 "```\n\ndevagent-sig v1", "{noformat}\n\ndevagent-release v1", "```",
                 "``` \t", " ```\ndevagent-sig v1", "{noformat} x\ndevagent-sig v1",
                 "```\ndevagent-sig v2", "```\ndevagent-release", "text\n```\ndevagent-sig v1",
                 "~~~\ndevagent-sig v1"):
        assert sow.comment_kind(body) == "plain", repr(body)


# ---- the CLI ----------------------------------------------------------------------

def test_cli_normalize_and_kind(tmp_path):
    f = _write(tmp_path / "t", b"\xef\xbb\xbf  caf\xc3\xa9 \r\nx\t\r\n\r\n")
    r = _cli("normalize", f)
    assert (r.returncode, r.stdout) == (0, b"  caf\xc3\xa9\nx")
    r = _cli("normalize", "--title", f)
    assert (r.returncode, r.stdout) == (0, b"caf\xc3\xa9\nx")
    for data, kind in ((b"\r\ndevagent-scope: +a\r\n", b"widening\n"),
                       (b"```\ndevagent-sig v1\n```\n", b"signature\n"),
                       (b"hello\n", b"plain\n")):
        r = _cli("kind", _write(tmp_path / "k", data))
        assert (r.returncode, r.stdout) == (0, kind), data


def test_cli_usage_is_exit_2(tmp_path):
    f = _write(tmp_path / "f", b"x")
    for args in ((), ("nope",), ("normalize",), ("normalize", f, f), ("normalize", "--title"),
                 ("normalize", "--title", "--title", f), ("normalize", "--x", f), ("kind",),
                 ("kind", f, f), ("canon", "k", f), ("hash", "k", f, f, f), ("hash",)):
        r = _cli(*args)
        assert (r.returncode, r.stdout) == (2, b""), args
        assert r.stderr.startswith(b"usage: sow.py"), args


def test_cli_could_not_run_is_exit_3(tmp_path):
    good_f = _write(tmp_path / "gf", b'{"title":"T","body":"B"}')
    good_c = _write(tmp_path / "gc", b'{"trusted":[]}')
    assert _cli("hash", "k", good_f, good_c).returncode == 0
    missing = tmp_path / "missing"
    for args in (("normalize", missing), ("kind", missing),
                 ("canon", "k", missing, good_c), ("hash", "k", good_f, missing)):
        assert _cli(*args).returncode == 3, args
    bad_fields = (b"", b"not json", b"[]", b'{"title":"T"}', b'{"title":1,"body":"B"}',
                  b'{"title":"T","body":null}', b'{"title":"T","title":"U","body":"B"}',
                  b'\xff{"title":"T","body":"B"}')
    for n, data in enumerate(bad_fields):
        f = _write(tmp_path / ("bf%d" % n), data)
        r = _cli("hash", "k", f, good_c)
        assert (r.returncode, r.stdout) == (3, b""), data
    bad_comments = (b"{}", b'{"trusted":{}}', b'{"trusted":[1]}', b'{"trusted":[{"id":"1"}]}',
                    b'{"trusted":[{"id":1,"body":"x"}]}', b'{"trusted":[{"id":"1","body":2}]}',
                    b'{"trusted":[{"id":"1","body":"a"},{"id":"1","body":"b"}]}')
    for n, data in enumerate(bad_comments):
        c = _write(tmp_path / ("bc%d" % n), data)
        r = _cli("hash", "k", good_f, c)
        assert (r.returncode, r.stdout) == (3, b""), data


def test_canonical_malformed_comment_entry_is_value_error(sow):
    # In-process callers get ValueError, never KeyError or TypeError (the
    # CLI's exit 3 catches ValueError only).
    for comments in ([{"id": "1"}], [{"body": "b"}], ["not a mapping"], [None], [["1", "b"]]):
        with pytest.raises(ValueError):
            sow.canonical(KAT_KEY, "T", "B", comments)


# ---- classify: the trusted set (Task 5) ----------------------------------------

G = "2002"   # a granted account
T0 = "2026-11-01T09:00:00Z"


def _crec(cid, author=G, created=T0, last_edited="", body="hello", atype="user"):
    return {"id": cid, "author": author, "atype": atype, "created": created,
            "last_edited": last_edited, "body": body}


def _edit(cid, time, actor=G):
    """A bc_rec_parse object for an edited-comment record."""
    return {"time": time, "seq": "?", "actor": actor, "atype": "user", "kind": "edited-comment",
            "detail": cid, "id": cid, "rest": None}


FULL = {"edited-comment": "full"}


def _trusted_ids(doc):
    return [c["id"] for c in doc["trusted"]]


def test_classify_shape(sow):
    doc = sow.classify([_crec("501", body="a\r\n"), _crec("502", author="3003")], [], FULL, {G})
    assert list(doc) == ["total", "granted", "trusted", "meta"]
    assert doc["total"] == 2
    assert doc["granted"] == [G]
    assert doc["trusted"] == [{"id": "501", "author": G, "created": T0, "body": "a\r\n"}]
    assert doc["meta"] == [
        {"id": "501", "granted": True, "created": T0, "last_edited": "", "kind": "plain", "trusted": True},
        {"id": "502", "granted": False, "created": T0, "last_edited": "", "kind": "plain", "trusted": False},
    ]


def test_classify_kind_then_author(sow):
    doc = sow.classify([_crec("1", body="devagent-scope: x"),
                        _crec("2", body="```\ndevagent-release v1 y\n```"),
                        _crec("3", author="3003"), _crec("4", author="?"), _crec("5")],
                       [], FULL, {G})
    assert _trusted_ids(doc) == ["5"]
    assert [m["kind"] for m in doc["meta"]] == ["widening", "signature", "plain", "plain", "plain"]


@pytest.mark.parametrize("last, edits, kinds, trusted", [
    ("", [], {}, True),                                                    # never edited
    ("2026-11-01T10:00:00Z", [_edit("1", "2026-11-01T10:00:00Z")], FULL, True),     # equal
    ("2026-11-01T10:05:00Z", [_edit("1", "2026-11-01T10:00:00Z"),
                              _edit("1", "2026-11-01T10:10:00Z")], FULL, True),     # earlier
    ("2026-11-01T10:05:00Z", [_edit("1", "2026-11-01T10:00:00Z")], FULL, False),    # later
    ("2026-11-01T10:00:00Z", [], FULL, False),                                      # no record
    ("2026-11-01T10:00:00Z", [_edit("2", "2026-11-01T10:00:00Z")], FULL, False),    # another id's
    ("2026-11-01T10:00:00Z", [_edit("1", "2026-11-01T10:00:00Z")],
     {"edited-comment": "last-edit-only"}, False),                                  # partial
    ("2026-11-01T10:00:00Z", [_edit("1", "2026-11-01T10:00:00Z")], {}, False),      # unsupported
    ("2026-11-01T10:00:00Z", [_edit("1", "2026-11-01T09:30:00Z", actor="3003"),
                              _edit("1", "2026-11-01T10:00:00Z")], FULL, False),    # an outsider edit
    ("2026-11-01T10:00:00Z", [_edit("1", "2026-11-01T10:00:00Z", actor="?")], FULL, False),
])
def test_classify_last_edited_rule(sow, last, edits, kinds, trusted):
    doc = sow.classify([_crec("1", last_edited=last)], edits, kinds, {G})
    assert doc["meta"][0]["trusted"] is trusted
    assert _trusted_ids(doc) == (["1"] if trusted else [])


def _jsonl(objs):
    return b"".join(json.dumps(o).encode() + b"\n" for o in objs)


def _classify_files(tmp_path, crecs=b"", events=b"", kinds=b"edited-comment\tfull\n", granted=b"2002\n"):
    paths = []
    for name, data in (("crecs.jsonl", crecs), ("events.jsonl", events), ("kinds.tsv", kinds),
                       ("granted", granted)):
        paths.append(_write(tmp_path / name, data))
    return paths


def test_cli_classify(tmp_path):
    crecs = _jsonl([_crec("501", body="caf" + chr(0xE9) + "\n"), _crec("502", author="3003")])
    events = _jsonl([_edit("9", "2026-11-01T10:00:00Z"),
                     {"time": T0, "seq": "11", "actor": G, "atype": "user", "kind": "commented",
                      "detail": "501", "id": "501", "rest": None}])
    r = _cli("classify", *_classify_files(tmp_path, crecs, events))
    assert (r.returncode, r.stderr) == (0, b"")
    assert r.stdout.endswith(b"}\n") and b"caf\xc3\xa9" in r.stdout
    doc = json.loads(r.stdout)
    assert _trusted_ids(doc) == ["501"] and doc["total"] == 2 and doc["granted"] == [G]
    # The output feeds canonical as is: unique string ids.
    c = _write(tmp_path / "comments.json", r.stdout)
    f = _write(tmp_path / "fields.json", b'{"title":"T","body":"B"}')
    assert _cli("hash", "k", f, c).returncode == 0
    # Empty inputs: no comments at all.
    r = _cli("classify", *_classify_files(tmp_path / "..", b"", b"", b"edited-comment\tfull\n", b""))
    assert r.returncode == 0
    assert json.loads(r.stdout) == {"total": 0, "granted": [], "trusted": [], "meta": []}


def test_cli_classify_usage_is_exit_2(tmp_path):
    f = _write(tmp_path / "f", b"")
    for args in (("classify",), ("classify", f, f, f), ("classify", f, f, f, f, f)):
        r = _cli(*args)
        assert (r.returncode, r.stdout) == (2, b""), args


def test_cli_classify_malformed_is_exit_3(tmp_path):
    good = _crec("1")
    bad_crecs = (
        b"not json\n", b"[]\n", b"\n", _jsonl([good]) + b"\n" + _jsonl([_crec("2")]),
        _jsonl([good, good]),                                   # repeated id
        _jsonl([dict(good, id=1)]), _jsonl([dict(good, id="")]), _jsonl([dict(good, id="a b")]),
        _jsonl([{k: v for k, v in good.items() if k != "body"}]),
        _jsonl([dict(good, author=None)]), _jsonl([dict(good, created="yesterday")]),
        _jsonl([dict(good, last_edited=None)]), _jsonl([dict(good, last_edited="2026-11-01")]),
        _jsonl([dict(good, body=5)]), b'{"id":"1","id":"2"}\n', b"\xff\n",
        b'{"id":"1","author":"2002","atype":"user","created":"' + T0.encode()
        + b'","last_edited":"","body":"\\ud800"}\n',          # a lone surrogate
        b"[" * 100000 + b"\n",
    )
    for n, data in enumerate(bad_crecs):
        d = tmp_path / ("c%d" % n)
        d.mkdir()
        r = _cli("classify", *_classify_files(d, crecs=data))
        assert (r.returncode, r.stdout, r.stderr) == (3, b"", b"sow: could not run\n"), data[:80]
    edit = _edit("1", "2026-11-01T10:00:00Z")
    bad_events = (b"x\n", b"1\n", _jsonl([{"kind": 5}]), _jsonl([dict(edit, time="soon")]),
                  _jsonl([dict(edit, actor=None)]), _jsonl([{k: v for k, v in edit.items() if k != "id"}]))
    for n, data in enumerate(bad_events):
        d = tmp_path / ("e%d" % n)
        d.mkdir()
        r = _cli("classify", *_classify_files(d, crecs=_jsonl([good]), events=data))
        assert (r.returncode, r.stdout) == (3, b""), data
    bad_kinds = (b"edited-comment full\n", b"edited-comment\tfull\nedited-comment\tfull\n",
                 b"edited-comment\tfull\textra\n", b"\n")
    for n, data in enumerate(bad_kinds):
        d = tmp_path / ("k%d" % n)
        d.mkdir()
        r = _cli("classify", *_classify_files(d, crecs=_jsonl([good]), kinds=data))
        assert (r.returncode, r.stdout) == (3, b""), data
    d = tmp_path / "g"
    d.mkdir()
    r = _cli("classify", *_classify_files(d, crecs=_jsonl([good]), granted=b"2002\n\n"))
    assert (r.returncode, r.stdout) == (3, b"")
    r = _cli("classify", tmp_path / "missing", *_classify_files(tmp_path / "g")[1:])
    assert r.returncode == 3
