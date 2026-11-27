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


# --- Task 5: write_estimates, the write path that #741 calls ---------------------

def _wbs(tmp_path, text, name="WBS.md"):
    p = tmp_path / name
    p.write_bytes(text.encode("utf-8"))
    return p


def _record_bytes(tmp_path):
    rp = tmp_path / we.RECORD_NAME
    return rp.read_bytes() if rp.exists() else None


def test_unedited_approval_then_confirmed(tmp_path):
    p = _wbs(tmp_path, "# t\n\n- [ ] One {issue: Issue-1, est: ?w, tok: ?M}\n")
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h", "tok": "1-3M"}, "derived")
    assert (res.rc, res.wrote) == (0, True)
    assert res.lines == ["Issue-1: est set to '4-6h' (derived)", "Issue-1: tok set to '1-3M' (derived)"]
    assert p.read_text() == ("# t\n\n- [ ] One {issue: Issue-1, est: 4-6h, tok: 1-3M, "
                             "est_src: derived, tok_src: derived}\n")
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "8-10h", "tok": "2-4M"}, "confirmed")
    assert res.rc == 0
    assert p.read_text() == ("# t\n\n- [ ] One {issue: Issue-1, est: 8-10h, tok: 2-4M, "
                             "est_src: confirmed, tok_src: confirmed}\n")
    assert _record_bytes(tmp_path).decode() == (
        HEADER + '{"issue": "Issue-1", "key": "est", "value": "8-10h", "src": "confirmed"}\n'
        '{"issue": "Issue-1", "key": "tok", "value": "2-4M", "src": "confirmed"}\n')


def test_edited_approval_then_confirmed(tmp_path):
    p = _wbs(tmp_path, "# t\n\n- [ ] One {issue: Issue-1, est: ?w}\n")
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h"}, "edited")
    assert res.rc == 0
    after = p.read_bytes()
    assert after == b"# t\n\n- [ ] One {issue: Issue-1, est: 4-6h}\n"
    assert _record_bytes(tmp_path) is None
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "8-10h"}, "confirmed")
    assert (res.rc, res.wrote) == (0, False)
    assert res.lines == ["Issue-1: est kept '4-6h' (operator-owned: no est_src); not replaced by '8-10h'"]
    assert p.read_bytes() == after


@pytest.mark.parametrize("eol", ["\n", "\r\n"])
def test_write_changes_one_line(tmp_path, eol):
    text = eol.join([
        "#  odd  WBS", "", "Some prose {not: meta}.", "",
        "- [ ] Epic {est: 2w}",
        '  - [ ] Leaf {issue: Issue-1,est:"?w" ,  owner: @me}',
        "  - [x] Other {issue: Issue-2, est: 1w}", ""])
    p = _wbs(tmp_path, text)
    exp = tmp_path / "expected.md"
    assert wbs_bytes.set_keys(str(p), str(exp), "Leaf {", [
        ("est", "4-6h"), ("est_src", "confirmed"), ("tok", "1-3M"), ("tok_src", "confirmed")]) == 0
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h", "tok": "1-3M"}, "confirmed")
    assert res.rc == 0
    assert p.read_bytes() == exp.read_bytes()


def test_wbs_is_written_before_the_record(tmp_path, monkeypatch):
    p = _wbs(tmp_path, "# t\n\n- [ ] One {issue: Issue-1, est: ?w}\n")
    real = we.wbs_parser.write_document
    order = []
    monkeypatch.setattr(we.wbs_parser, "write_document",
                        lambda path, text, **kw: (order.append(os.path.basename(str(path))),
                                                  real(path, text, **kw)))
    assert we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h"}, "confirmed").rc == 0
    assert order == ["WBS.md", we.RECORD_NAME]


def test_record_failure_after_wbs_write(tmp_path, monkeypatch):
    p = _wbs(tmp_path, "# t\n\n- [ ] One {issue: Issue-1, est: ?w}\n")

    def boom(self):
        raise OSError(28, "No space left on device")
    monkeypatch.setattr(we.Record, "save", boom)
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h"}, "confirmed", project="proj")
    rp = tmp_path / we.RECORD_NAME
    assert res.rc == 1
    assert res.lines[-1] == (
        f"WBS.md was written but {rp} was not ([Errno 28] No space left on device); the keys just "
        "written have no record entry and are operator-owned; fix the cause, reset them to ?w, "
        f"and re-run: bash {we.PLUGIN_ROOT}/scripts/wbs-estimate.sh confirm proj Issue-1")
    assert p.read_text() == "# t\n\n- [ ] One {issue: Issue-1, est: 4-6h, est_src: confirmed}\n"
    monkeypatch.undo()
    # the next run never replaces that key
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "8-10h"}, "confirmed")
    assert res.lines == ["Issue-1: est_src: confirmed has no record entry; est is operator-owned "
                         "(remove est_src, or reset est to ?w to hand it back)",
                         "Issue-1: est kept '4-6h' (operator-owned: est_src has no record entry); "
                         "not replaced by '8-10h'"]
    # the printed remedy: reset to ?w, re-run; the key is written with its entry
    p.write_text(p.read_text().replace("est: 4-6h", "est: ?w"))
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h"}, "confirmed")
    assert res.rc == 0
    assert p.read_text() == "# t\n\n- [ ] One {issue: Issue-1, est: 4-6h, est_src: confirmed}\n"
    assert we.load_record(rp).get(("issue", "Issue-1"), "est") == ("4-6h", "confirmed")


def test_check_vetoes_a_regenerated_line(tmp_path, monkeypatch):
    text = "# t\n\n- [ ] One {issue: Issue-1, est: ?w, est: ?w}\n"
    p = _wbs(tmp_path, text)
    monkeypatch.setattr(we.wbs_parser, "splice_node_line", lambda body, meta: body)
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h"}, "confirmed")
    assert res.rc == 1 and not res.wrote
    assert res.lines[-1].startswith(f"cannot write {p}: ")
    assert p.read_bytes() == text.encode() and _record_bytes(tmp_path) is None


def test_uneditable_line_writes_nothing(tmp_path):
    text = "# t\n\n- [ ] One {issue: Issue-1, est: ?w, est: ?w}\n"
    p = _wbs(tmp_path, text)
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h"}, "confirmed")
    assert res.rc == 1
    assert res.lines[-1] == "Issue-1: line 3 cannot be edited in place; nothing written"
    assert p.read_bytes() == text.encode() and _record_bytes(tmp_path) is None


def test_unreadable_record_writes_nothing(tmp_path):
    text = "# t\n\n- [ ] One {issue: Issue-1, est: ?w}\n"
    p = _wbs(tmp_path, text)
    rp = tmp_path / we.RECORD_NAME
    rp.write_bytes(b"<<<<<<< HEAD\n")
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h"}, "confirmed")
    assert res.rc == 1 and len(res.lines) == 1
    assert res.lines[0].startswith(f"ownership record {rp} is unreadable (")
    assert p.read_bytes() == text.encode() and rp.read_bytes() == b"<<<<<<< HEAD\n"


def test_path_target_on_a_bare_issueless_leaf(tmp_path):
    p = _wbs(tmp_path, "# t\n\n- [ ] Epic\n  - [ ] Write docs\n")
    res = we.write_estimates(p, {"path": ["Epic", "Write docs"]}, {"tok": "1-3M"}, "derived")
    assert res.rc == 0 and res.lines == ["'Write docs': tok set to '1-3M' (derived)"]
    assert p.read_text() == "# t\n\n- [ ] Epic\n  - [ ] Write docs {tok: 1-3M, tok_src: derived}\n"
    assert _record_bytes(tmp_path).decode() == (
        HEADER + '{"path": ["Epic", "Write docs"], "key": "tok", "value": "1-3M", "src": "derived"}\n')


def test_duplicate_rows_write_nothing(tmp_path):
    text = "# t\n\n- [ ] A {issue: Issue-1, est: ?w}\n- [ ] B {issue: Issue-1, est: ?w}\n"
    p = _wbs(tmp_path, text)
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h"}, "confirmed")
    assert (res.rc, res.wrote) == (0, False)
    assert res.lines == ["Issue-1: 2 rows name this issue (lines 3, 4); no estimate key written"]
    assert p.read_bytes() == text.encode()


def test_issue_node_with_children_writes_nothing(tmp_path):
    text = "# t\n\n- [ ] A {issue: Issue-1, est: ?w}\n  - [ ] sub\n"
    p = _wbs(tmp_path, text)
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "4-6h"}, "confirmed")
    assert (res.rc, res.lines) == (0, ["Issue-1: the issue's row (line 3) has children; "
                                       "no estimate key written"])
    assert p.read_bytes() == text.encode()


def test_no_leaf_without_add_missing(tmp_path):
    text = "# t\n\n- [ ] A {issue: Issue-1}\n"
    p = _wbs(tmp_path, text)
    res = we.write_estimates(p, {"issue": "Issue-7"}, {"est": "4-6h"}, "confirmed")
    assert (res.rc, res.lines) == (1, ["Issue-7: no WBS.md row names this issue; no estimate key written"])
    assert p.read_bytes() == text.encode()


def test_added_leaf_under_unassigned(tmp_path):
    devdoc = tmp_path
    (devdoc / "Issue-7").mkdir()
    (devdoc / "Issue-7" / "checklist.md").write_text(
        "## Revision 1\n\n- [x]  0. pull\n- [ ]  1. research\n", encoding="utf-8")
    text = "# t\n\n- [ ] A {issue: Issue-1}\n"
    p = _wbs(tmp_path, text)
    res = we.write_estimates(p, {"issue": "Issue-7"}, {"est": "4-6h", "tok": "1-3M"}, "confirmed",
                             devdoc_dir=devdoc, add_missing=True)
    assert res.rc == 0
    assert p.read_text() == text + (
        "- [ ] Unassigned\n"
        "  - [~] Issue-7 {issue: Issue-7, est: 4-6h, est_src: confirmed, tok: 1-3M, "
        "tok_src: confirmed, status_src: checklist}\n")
    # no checklist: pending, no status_src; an existing Unassigned is reused
    res = we.write_estimates(p, {"issue": "Issue-8"}, {"est": "1h"}, "confirmed",
                             devdoc_dir=devdoc, add_missing=True)
    assert res.rc == 0
    assert p.read_text().endswith("  - [ ] Issue-8 {issue: Issue-8, est: 1h, est_src: confirmed}\n")


def test_excluded_issue_is_not_added(tmp_path):
    text = "# t\n\n<!-- wbs-exclude: Issue-7 -->\n- [ ] A {issue: Issue-1}\n"
    p = _wbs(tmp_path, text)
    res = we.write_estimates(p, {"issue": "Issue-7"}, {"est": "4-6h"}, "confirmed", add_missing=True)
    assert (res.rc, res.wrote) == (0, False)
    assert res.lines == ["Issue-7 is listed in a wbs-exclude line (line 3); not added"]
    assert p.read_bytes() == text.encode()


def test_sources_find_the_leaf_by_the_shared_rule(tmp_path):
    p = _wbs(tmp_path, "# t\n\n- [ ] Twelve {issue: Issue-PROJ-12, est: ?w}\n")
    sources = [{"prefix": "Issue-", "backend": "jira", "keyprefix": "PROJ"}]
    res = we.write_estimates(p, {"issue": "Issue-12"}, {"est": "4-6h"}, "confirmed",
                             sources=sources, add_missing=True)
    assert res.rc == 0
    assert p.read_text() == "# t\n\n- [ ] Twelve {issue: Issue-PROJ-12, est: 4-6h, est_src: confirmed}\n"
    # the entry is keyed by the leaf's issue value as written
    assert we.load_record(tmp_path / we.RECORD_NAME).get(("issue", "Issue-PROJ-12"), "est") == (
        "4-6h", "confirmed")


# --- Task 10: documentation ------------------------------------------------------

def test_spec_and_command_doc_name_the_estimate_write_path():
    spec = (REPO / "docs" / "specs" / "2026-05-19-devagent-plugin-design.md").read_text(encoding="utf-8")
    s138 = spec[spec.index("### 13.8 "):spec.index("## 14. ")]
    wbs_md = (REPO / "commands" / "wbs.md").read_text(encoding="utf-8")
    template = (REPO / "templates" / "wbs_template.md").read_text(encoding="utf-8")
    for doc, name in ((s138, "spec 13.8"), (wbs_md, "commands/wbs.md")):
        for term in ("WBS-ownership.jsonl", "est_src", "tok_src", "wbs-estimate.sh"):
            assert term in doc, (name, term)
    # the record's example and its empty form are in 13.8, byte for byte
    assert EXAMPLE.rstrip("\n") in s138
    assert '{"devagent_wbs_ownership": 1}' in s138
    # the "only ..." claim of `wbs update` names the stale provenance key
    assert "stale" in wbs_md[wbs_md.index("- `update [--offline]`"):wbs_md.index("- `order [--dry-run]`")]
    assert "est_src" in template and "operator-owned" in template
    assert "wbs-estimate.sh (#754; lib/wbs-estimate.py)" in spec


# --- final-review fixes -----------------------------------------------------------

import subprocess  # noqa: E402


def _git(d, *args):
    return subprocess.run(["git", "-C", str(d), *args], capture_output=True, text=True)


def _repo(tmp_path):
    for a in (("init", "-q", "-b", "main"), ("config", "user.email", "t@example.com"),
              ("config", "user.name", "T")):
        assert _git(tmp_path, *a).returncode == 0


def test_conflicted_record_remedy_resolves_a_real_merge(tmp_path):
    _repo(tmp_path)
    p = _wbs(tmp_path, "# t\n\n- [ ] A {issue: Issue-1, est: ?w}\n- [ ] B {issue: Issue-2, est: ?w}\n"
                       "- [ ] C {issue: Issue-3, est: ?w}\n")
    rp = tmp_path / we.RECORD_NAME
    rp.write_text(HEADER, encoding="utf-8")
    _git(tmp_path, "add", "-A"); _git(tmp_path, "commit", "-q", "-m", "seed")
    _git(tmp_path, "checkout", "-q", "-b", "side")
    rp.write_text(HEADER + '{"issue": "Issue-2", "key": "est", "value": "2h", "src": "confirmed"}\n')
    _git(tmp_path, "commit", "-q", "-am", "side")
    _git(tmp_path, "checkout", "-q", "main")
    rp.write_text(HEADER + '{"issue": "Issue-1", "key": "est", "value": "1h", "src": "confirmed"}\n')
    _git(tmp_path, "commit", "-q", "-am", "main")
    assert _git(tmp_path, "merge", "-q", "side").returncode != 0
    res = we.write_estimates(p, {"issue": "Issue-3"}, {"est": "3h"}, "confirmed")
    assert res.rc == 1
    line = res.lines[0]
    assert "has a merge conflict" in line and "checkout --" not in line
    assert f"git -C {tmp_path} add {we.RECORD_NAME}" in line
    # the remedy as printed: keep both sides' entry lines, then git add
    rp.write_text(HEADER + '{"issue": "Issue-1", "key": "est", "value": "1h", "src": "confirmed"}\n'
                  '{"issue": "Issue-2", "key": "est", "value": "2h", "src": "confirmed"}\n')
    assert _git(tmp_path, "add", we.RECORD_NAME).returncode == 0
    res = we.write_estimates(p, {"issue": "Issue-3"}, {"est": "3h"}, "confirmed")
    assert res.rc == 0
    assert we.load_record(rp).get(("issue", "Issue-3"), "est") == ("3h", "confirmed")


def test_committed_unreadable_record_remedy_is_not_a_checkout(tmp_path):
    _repo(tmp_path)
    p = _wbs(tmp_path, "# t\n\n- [ ] A {issue: Issue-1, est: ?w}\n")
    rp = tmp_path / we.RECORD_NAME
    rp.write_text("<<<<<<< HEAD\n", encoding="utf-8")
    _git(tmp_path, "add", "-A"); _git(tmp_path, "commit", "-q", "-m", "markers committed")
    res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "1h"}, "confirmed")
    line = res.lines[0]
    assert res.rc == 1 and "checkout --" not in line
    assert "the committed copy is unreadable too" in line
    # the remedy: delete it (every key then an orphan until reset), and confirm writes
    rp.unlink()
    assert we.write_estimates(p, {"issue": "Issue-1"}, {"est": "1h"}, "confirmed").rc == 0


def test_path_target_on_a_duplicated_identity_writes_nothing(tmp_path):
    text = ("# t\n\n- [ ] G\n  - [ ] one {issue: Issue-5, est: 4h, est_src: confirmed}\n"
            "  - [ ] two {issue: Issue-5, est: 4h, est_src: confirmed}\n")
    p = _wbs(tmp_path, text)
    (tmp_path / we.RECORD_NAME).write_text(
        HEADER + '{"issue": "Issue-5", "key": "est", "value": "4h", "src": "confirmed"}\n')
    res = we.write_estimates(p, {"path": ["G", "two"]}, {"est": "9h"}, "confirmed")
    assert (res.rc, res.wrote) == (0, False)
    assert res.lines == ["'two': its identity Issue-5 names 2 rows (lines 4, 5); no estimate key written"]
    assert p.read_bytes() == text.encode()


def test_sources_generator_keeps_the_shared_exclusion_rule(tmp_path):
    text = "# t\n\n<!-- wbs-exclude: Issue-PROJ-12 -->\n- [ ] A {issue: Issue-1}\n"
    p = _wbs(tmp_path, text)
    gen = (s for s in [{"prefix": "Issue-", "backend": "jira", "keyprefix": "PROJ"}])
    res = we.write_estimates(p, {"issue": "Issue-12"}, {"est": "1h"}, "confirmed",
                             sources=gen, add_missing=True)
    assert res.lines == ["Issue-12 is listed in a wbs-exclude line (line 3); not added"]
    assert p.read_bytes() == text.encode()


def test_path_identity_with_an_empty_text_writes_nothing(tmp_path):
    # The record's reader refuses an empty path component, so the writer must
    # never save one: a leaf or an ancestor with no text has no path identity.
    for text, path in (("# t\n\n- [ ] Epic\n  - [ ] {est: ?w}\n", ["Epic", ""]),
                       ("# t\n\n- [ ] {est: ?w}\n  - [ ] leaf {est: ?w}\n", ["", "leaf"])):
        p = _wbs(tmp_path, text)
        res = we.write_estimates(p, {"path": path}, {"est": "4h"}, "confirmed")
        assert (res.rc, res.wrote) == (1, False)
        assert res.lines == [f"'{path[-1]}': a path with an empty row text has no record identity; "
                             "no estimate key written"]
        assert p.read_bytes() == text.encode()
        assert not (tmp_path / we.RECORD_NAME).exists()


def test_a_saved_record_loads_ok(tmp_path):
    # Anything Record.save writes, load_record reads back as `ok`, unchanged.
    path = tmp_path / we.RECORD_NAME
    rec = we.Record(path, "absent")
    rec.set(("issue", "Issue-1"), "est", "4-6h", "confirmed")
    rec.set(("issue", "Issue-1"), "tok", "1M", "derived")
    rec.set(("path", ("Epic", "leaf é")), "est", "2h", "derived")
    rec.save()
    back = we.load_record(path)
    assert (back.status, back.entries) == ("ok", rec.entries)


def test_orphan_reset_to_placeholder_end_to_end_reports_no_orphan(tmp_path):
    # r4 R1 for an orphan, through write_estimates (reconcile, then apply):
    # a handed-back key is written with one line, never called operator-owned.
    for meta in ("est: ?w, est_src: confirmed", "est_src: mine"):
        p = _wbs(tmp_path, f"# t\n\n- [ ] A {{issue: Issue-1, {meta}}}\n")
        rp = tmp_path / we.RECORD_NAME
        if rp.exists():
            rp.unlink()
        res = we.write_estimates(p, {"issue": "Issue-1"}, {"est": "2h"}, "confirmed")
        assert (res.rc, res.lines) == (0, ["Issue-1: est set to '2h' (confirmed)"])
        assert we.load_record(rp).get(("issue", "Issue-1"), "est") == ("2h", "confirmed")
