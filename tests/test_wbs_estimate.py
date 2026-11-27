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


# --- Task 4: reconcile and the write rules, on a parsed tree --------------------

def _tree(*lines):
    return we.wbs_parser.parse_text("# t\n\n" + "\n".join(lines) + "\n")


def _rec(entries=None, status="ok"):
    return we.Record("/nonexistent/WBS-ownership.jsonl", status, None, entries or {})


I1 = ("issue", "Issue-1")


def _node(tree, i=0):
    return tree["children"][i]


def test_reconcile_marker_removed():
    t = _tree("- [ ] A {issue: Issue-1, est: 4-6h}")
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    assert we.reconcile(t, r) == [
        "Issue-1: est_src removed by hand; est '4-6h' is operator-owned (record entry dropped)"]
    assert _node(t)["meta"] == {"issue": "Issue-1", "est": "4-6h"}
    assert r.entries == {}


@pytest.mark.parametrize("pv", ["derived", "mine"])
def test_reconcile_src_changed(pv):
    t = _tree(f"- [ ] A {{issue: Issue-1, est: 4-6h, est_src: {pv}}}")
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    assert we.reconcile(t, r) == [
        f"Issue-1: est_src changed to '{pv}' (recorded confirmed); est is operator-owned (record entry dropped)"]
    assert _node(t)["meta"] == {"issue": "Issue-1", "est": "4-6h", "est_src": pv}
    assert r.entries == {}
    # from then on an orphan (or unrecognised): nothing changes
    msgs = we.reconcile(t, r)
    assert _node(t)["meta"]["est_src"] == pv and len(msgs) == 1


def test_reconcile_hand_edit():
    t = _tree("- [ ] A {issue: Issue-1, est: 8h, est_src: confirmed, owner: @me}")
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    assert we.reconcile(t, r) == [
        "Issue-1: est edited by hand (recorded '4-6h', found '8h'); est_src removed, value kept"]
    assert _node(t)["meta"] == {"issue": "Issue-1", "est": "8h", "owner": "@me"}
    assert r.entries == {}


def test_reconcile_hand_edit_deleted_value():
    t = _tree("- [ ] A {issue: Issue-1, est_src: confirmed}")
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    assert we.reconcile(t, r) == [
        "Issue-1: est edited by hand (recorded '4-6h', found no value); est_src removed, value kept"]
    assert _node(t)["meta"] == {"issue": "Issue-1"}
    assert r.entries == {}


def test_reconcile_owned_is_untouched():
    t = _tree("- [ ] A {issue: Issue-1, est: 4-6h, est_src: confirmed}")
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    assert we.reconcile(t, r) == []
    assert _node(t)["meta"]["est_src"] == "confirmed"
    assert r.entries == {(I1, "est"): ("4-6h", "confirmed")} and not r.dirty


def test_reconcile_orphan_left_in_place():
    t = _tree("- [ ] A {issue: Issue-1, tok: 2M, tok_src: derived}")
    r = _rec()
    assert we.reconcile(t, r) == [
        "Issue-1: tok_src: derived has no record entry; tok is operator-owned "
        "(remove tok_src, or reset tok to ?w to hand it back)"]
    assert _node(t)["meta"]["tok_src"] == "derived" and r.entries == {}


def test_reconcile_orphans_are_capped_at_20():
    t = _tree(*[f"- [ ] L{i} {{issue: Issue-{i}, est: 1h, est_src: derived}}" for i in range(23)])
    msgs = we.reconcile(t, _rec())
    assert len(msgs) == 21
    assert msgs[-1] == "3 more orphans not shown"


def test_reconcile_unrecognised_value():
    t = _tree("- [ ] A {issue: Issue-1, est: 1w, est_src: mine}")
    r = _rec()
    assert we.reconcile(t, r) == [
        "Issue-1: est_src: 'mine' is not confirmed or derived; est is operator-owned (nothing changed)"]
    assert _node(t)["meta"]["est_src"] == "mine"


def test_requoted_value_is_not_an_edit():
    t = _tree('- [ ] A {issue: Issue-1, est: "4-6h", est_src: confirmed}')
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    assert we.reconcile(t, r) == []
    assert r.entries == {(I1, "est"): ("4-6h", "confirmed")}


def test_equal_bounds_respelling_is_an_edit():
    t = _tree("- [ ] A {issue: Issue-1, est: 32-48h, est_src: confirmed}")
    r = _rec({(I1, "est"): ("4-6d", "confirmed")})
    assert we.reconcile(t, r) == [
        "Issue-1: est edited by hand (recorded '4-6d', found '32-48h'); est_src removed, value kept"]


@pytest.mark.parametrize("cur", [None, "?w", "?"])
@pytest.mark.parametrize("src", ["confirmed", "derived", "edited"])
def test_apply_fills_absent_and_placeholder(cur, src):
    meta = "issue: Issue-1" + ("" if cur is None else f", est: {cur}")
    t = _tree(f"- [ ] A {{{meta}}}")
    r = _rec()
    n = _node(t)
    assert we.apply(n, r, I1, {"est": "4-6h"}, src) == [f"Issue-1: est set to '4-6h' ({src})"]
    if src == "edited":
        assert n["meta"] == {"issue": "Issue-1", "est": "4-6h"}
        assert r.entries == {}
    else:
        assert n["meta"] == {"issue": "Issue-1", "est": "4-6h", "est_src": src}
        assert r.entries == {(I1, "est"): ("4-6h", src)}


@pytest.mark.parametrize("was", ["confirmed", "derived"])
def test_apply_confirmed_replaces_owned_confirmed_and_derived(was):
    t = _tree(f"- [ ] A {{issue: Issue-1, est: 1-2h, est_src: {was}}}")
    r = _rec({(I1, "est"): ("1-2h", was)})
    n = _node(t)
    assert we.apply(n, r, I1, {"est": "4-6h"}, "confirmed") == [
        "Issue-1: est replaced '1-2h' with '4-6h' (confirmed)"]
    assert n["meta"] == {"issue": "Issue-1", "est": "4-6h", "est_src": "confirmed"}
    assert r.entries == {(I1, "est"): ("4-6h", "confirmed")}


@pytest.mark.parametrize("src", ["derived", "edited"])
def test_apply_approval_never_replaces(src):
    t = _tree("- [ ] A {issue: Issue-1, est: 1-2h, est_src: confirmed}")
    r = _rec({(I1, "est"): ("1-2h", "confirmed")})
    n = _node(t)
    assert we.apply(n, r, I1, {"est": "4-6h"}, src) == [
        "Issue-1: est kept '1-2h' (operator-owned: approvals fill only absent or placeholder keys); "
        "not replaced by '4-6h'"]
    assert n["meta"]["est"] == "1-2h" and r.entries == {(I1, "est"): ("1-2h", "confirmed")}


@pytest.mark.parametrize("cur,shown", [("1w", "1w"), ("20pr", "20pr"), ('"maybe 3d"', "maybe 3d"),
                                       ("[1w, 2w]", "[1w, 2w]")])
def test_apply_keeps_operator_values(cur, shown):
    t = _tree(f"- [ ] A {{issue: Issue-1, est: {cur}}}")
    r = _rec()
    n = _node(t)
    before = dict(n["meta"])
    assert we.apply(n, r, I1, {"est": "4-6h"}, "confirmed") == [
        f"Issue-1: est kept '{shown}' (operator-owned: no est_src); not replaced by '4-6h'"]
    assert n["meta"] == before and r.entries == {}


def test_apply_kept_reasons_for_orphan_and_unrecognised():
    t = _tree("- [ ] A {issue: Issue-1, est: 1w, est_src: confirmed}",
              "- [ ] B {issue: Issue-2, est: 1w, est_src: mine}")
    r = _rec()
    assert we.apply(_node(t, 0), r, I1, {"est": "4-6h"}, "confirmed") == [
        "Issue-1: est kept '1w' (operator-owned: est_src has no record entry); not replaced by '4-6h'"]
    assert we.apply(_node(t, 1), r, ("issue", "Issue-2"), {"est": "4-6h"}, "confirmed") == [
        "Issue-2: est kept '1w' (operator-owned: est_src is not confirmed or derived); not replaced by '4-6h'"]


@pytest.mark.parametrize("src", ["confirmed", "derived"])
def test_apply_twice_is_silent(src):
    t = _tree("- [ ] A {issue: Issue-1, est: ?w}")
    r = _rec()
    n = _node(t)
    we.apply(n, r, I1, {"est": "4-6h", "tok": "1-3M"}, src)
    snap = (dict(n["meta"]), dict(r.entries))
    assert we.apply(n, r, I1, {"est": "4-6h", "tok": "1-3M"}, src) == []
    assert (n["meta"], r.entries) == snap


@pytest.mark.parametrize("values", [{"est": "3 days"}, {"tok": "12"}, {"est": "1M"}, {"cost": "1h"}, {}])
def test_apply_refuses_a_bad_value(values):
    t = _tree("- [ ] A {issue: Issue-1, est: ?w}")
    r = _rec()
    n = _node(t)
    with pytest.raises(ValueError):
        we.apply(n, r, I1, values, "confirmed")
    assert n["meta"] == {"issue": "Issue-1", "est": "?w"} and r.entries == {}
    with pytest.raises(ValueError):
        we.apply(n, r, I1, {"est": "4h"}, "guessed")


def test_placeholder_reset_hands_the_key_back():
    t = _tree("- [ ] A {issue: Issue-1, est: ?w, est_src: confirmed}")
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    n = _node(t)
    assert we.reconcile(t, r, nodes=[n]) == [
        "Issue-1: est edited by hand (recorded '4-6h', found '?w'); est_src removed, value kept"]
    assert we.apply(n, r, I1, {"est": "8-10h"}, "confirmed") == ["Issue-1: est set to '8-10h' (confirmed)"]
    assert n["meta"] == {"issue": "Issue-1", "est": "8-10h", "est_src": "confirmed"}
    assert r.entries == {(I1, "est"): ("8-10h", "confirmed")}


def test_orphan_reset_to_placeholder_is_written():
    t = _tree("- [ ] A {issue: Issue-1, est: ?w, est_src: derived}")
    r = _rec()
    n = _node(t)
    assert we.apply(n, r, I1, {"est": "8-10h"}, "confirmed") == ["Issue-1: est set to '8-10h' (confirmed)"]
    assert n["meta"] == {"issue": "Issue-1", "est": "8-10h", "est_src": "confirmed"}
    assert r.entries == {(I1, "est"): ("8-10h", "confirmed")}


def test_prune_drops_an_entry_without_a_leaf():
    t = _tree("- [ ] A {issue: Issue-1}")
    r = _rec({(("issue", "Issue-9"), "est"): ("1h", "confirmed"),
              (("path", ("Gone",)), "tok"): ("1M", "derived")})
    assert we.reconcile(t, r) == []
    assert len(r.entries) == 2
    assert we.reconcile(t, r, prune=True) == [
        "Issue-9: est record entry dropped (no single node matches it)",
        "'Gone': tok record entry dropped (no single node matches it)"]
    assert r.entries == {}


def test_duplicate_identity_matches_none():
    t = _tree("- [ ] A {issue: Issue-1, est: 8h, est_src: confirmed}",
              "- [ ] B {issue: Issue-1, est: 8h, est_src: confirmed}")
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    msgs = we.reconcile(t, r)
    # neither row is reconciled against the entry: both read as orphans
    assert [m.split(":")[0] for m in msgs] == ["Issue-1", "Issue-1"]
    assert all("has no record entry" in m for m in msgs)
    assert _node(t, 0)["meta"]["est_src"] == "confirmed" and _node(t, 1)["meta"]["est_src"] == "confirmed"
    assert r.entries == {(I1, "est"): ("4-6h", "confirmed")}


def test_rekey_path_entry_to_issue():
    t = _tree("- [ ] Epic", "  - [ ] Write docs {issue: Issue-5, est: 1-2h, est_src: derived}")
    path = ("path", ("Epic", "Write docs"))
    r = _rec({(path, "est"): ("1-2h", "derived")})
    assert we.reconcile(t, r) == ["Issue-5: est record entry re-keyed from path 'Epic > Write docs'"]
    assert r.entries == {(("issue", "Issue-5"), "est"): ("1-2h", "derived")}


def test_rekey_yields_to_an_existing_issue_entry():
    t = _tree("- [ ] Epic", "  - [ ] Write docs {issue: Issue-5, est: 1-2h, est_src: derived}")
    path = ("path", ("Epic", "Write docs"))
    r = _rec({(path, "est"): ("9h", "derived"), (("issue", "Issue-5"), "est"): ("1-2h", "derived")})
    assert we.reconcile(t, r) == []
    assert r.entries[(("issue", "Issue-5"), "est")] == ("1-2h", "derived")
    assert r.entries[(path, "est")] == ("9h", "derived")


def test_unreadable_record_changes_nothing():
    t = _tree("- [ ] A {issue: Issue-1, est: 8h, est_src: confirmed}")
    r = _rec(status="unreadable")
    r.why = "line 2 is not one JSON object"
    msgs = we.reconcile(t, r, prune=True)
    assert len(msgs) == 1 and msgs[0].startswith(
        "ownership record /nonexistent/WBS-ownership.jsonl is unreadable (line 2 is not one JSON object): "
        "no estimate key written or reconciled; ")
    assert _node(t)["meta"]["est_src"] == "confirmed"
    with pytest.raises(RuntimeError):
        we.apply(_node(t), r, I1, {"est": "4h"}, "confirmed")


def test_rekey_without_prune_lets_confirmed_supersede_derived():
    t = _tree("- [ ] Epic", "  - [ ] Write docs {issue: Issue-9, est: 1-2h, est_src: derived}")
    path = ("path", ("Epic", "Write docs"))
    r = _rec({(path, "est"): ("1-2h", "derived")})
    n = t["children"][0]["children"][0]
    msgs = we.reconcile(t, r, nodes=[n])
    assert msgs == ["Issue-9: est record entry re-keyed from path 'Epic > Write docs'"]
    assert not any("orphan" in m or "no record entry" in m for m in msgs)
    assert we.apply(n, r, ("issue", "Issue-9"), {"est": "4-6h"}, "confirmed") == [
        "Issue-9: est replaced '1-2h' with '4-6h' (confirmed)"]


def test_leaf_become_group_is_still_reconciled():
    t = _tree("- [ ] A {issue: Issue-1, est: 8h, est_src: confirmed}", "  - [ ] child")
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    assert we.reconcile(t, r) == [
        "Issue-1: est edited by hand (recorded '4-6h', found '8h'); est_src removed, value kept"]
    assert _node(t)["meta"] == {"issue": "Issue-1", "est": "8h"}


def test_uneditable_removal_keeps_entry():
    # A duplicated est_src key: the splice cannot remove it in place.
    t = _tree("- [ ] A {issue: Issue-1, est: 8h, est_src: x, est_src: confirmed}")
    r = _rec({(I1, "est"): ("4-6h", "confirmed")})
    assert we.reconcile(t, r) == [
        "Issue-1: est_src cannot be removed in place on line 3; left as is (record entry kept)"]
    assert _node(t)["meta"]["est_src"] == "confirmed"
    assert r.entries == {(I1, "est"): ("4-6h", "confirmed")}
    assert len(we.reconcile(t, r)) == 1  # reported again next run


def test_leaf_identity_and_index():
    t = _tree("- [ ] Epic", "  - [ ] Write docs", "  - [ ] Filed {issue: Issue-3}", "    - [ ] sub")
    epic = _node(t)
    docs, filed = epic["children"]
    assert we.leaf_identity(docs, [epic]) == ("path", ("Epic", "Write docs"))
    assert we.leaf_identity(filed, [epic]) == ("issue", "Issue-3")
    assert we.leaf_identity(epic, []) is None
    idx = we.index_leaves(t)
    assert idx[("issue", "Issue-3")] == [filed]
    assert idx[("path", ("Epic", "Filed", "sub"))] == [filed["children"][0]]


def test_record_sorts_issue_entries_then_path_entries(tmp_path):
    rec = we.load_record(tmp_path / we.RECORD_NAME)
    rec.set(("path", ("b",)), "est", "1h", "derived")
    rec.set(("issue", "Issue-2"), "tok", "1M", "derived")
    rec.set(("path", ("a", "z")), "tok", "1M", "derived")
    rec.set(("issue", "Issue-10"), "est", "1h", "confirmed")
    rec.set(("issue", "Issue-2"), "est", "9h", "confirmed")
    rec.save()
    keys = [l.split(', "value"')[0] for l in (tmp_path / we.RECORD_NAME).read_text().splitlines()[1:]]
    assert keys == ['{"issue": "Issue-10", "key": "est"', '{"issue": "Issue-2", "key": "est"',
                    '{"issue": "Issue-2", "key": "tok"', '{"path": ["a", "z"], "key": "tok"',
                    '{"path": ["b"], "key": "est"']
