"""Tests for scripts/lib/wbs-parser.py."""
import ast
import decimal
import importlib.util
import json
import os
import re
import stat
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
FIX = REPO / "tests" / "fixtures" / "wbs"
PARSER = str(REPO / "scripts" / "lib" / "wbs-parser.py")


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


wbs_parser = _load("wbs_parser", REPO / "scripts" / "lib" / "wbs-parser.py")
wbs_bytes = _load("wbs_bytes", REPO / "tests" / "helpers" / "wbs_bytes.py")


def test_parse_simple():
    tree = wbs_parser.parse_file(FIX / "simple.md")
    assert tree["title"] == "test WBS"
    assert len(tree["children"]) == 1
    top = tree["children"][0]
    assert top["text"] == "Top"
    assert top["state"] == "pending"
    assert top["meta"]["est"] == "2w"
    assert top["meta"]["milestone"] == "M1"
    assert top["meta"]["owner"] == "@me"
    assert len(top["children"]) == 2
    leaf_a = top["children"][0]
    assert leaf_a["state"] == "done"
    assert leaf_a["meta"]["issue"] == "Issue-1"


def test_parse_nested_depth():
    tree = wbs_parser.parse_file(FIX / "nested.md")
    root = tree["children"][0]
    subgoal_a = root["children"][0]
    subsub = subgoal_a["children"][0]
    assert subsub["text"] == "Subsubgoal A1"
    assert subsub["depth"] == 3
    assert subsub["meta"]["issue"] == "Issue-10"


def test_unknown_keys_preserved():
    tree = wbs_parser.parse_file(FIX / "unknown_keys.md")
    node = tree["children"][0]
    assert node["meta"]["jira"] == "PROJ-42"
    assert node["meta"]["severity"] == "high"
    assert node["meta_unknown_keys"] == ["jira", "severity"]
    leaf = node["children"][0]
    assert leaf["meta"]["custom_field"] == "value with spaces"
    assert "custom_field" in leaf["meta_unknown_keys"]


def test_meta_block_only_trailing_braces():
    """Braces in item text must not be swallowed into the meta block (B12).

    A `{...}` inside the item text before the real trailing `{issue: ...}` block
    used to be matched from the *first* brace, corrupting issue linkage.
    """
    tree = wbs_parser.parse_text(
        "# t\n- [ ] Refactor {foo} helper {issue: Issue-9, est: 1w}\n"
    )
    node = tree["children"][0]
    assert node["text"] == "Refactor {foo} helper"
    assert node["meta"]["issue"] == "Issue-9"
    assert node["meta"]["est"] == "1w"


def test_tab_indent_nests_not_flattened():
    """A tab-indented child must nest under its parent, not flatten (B12).

    A leading tab counted as a single indent char, so depth collapsed and the
    child became a sibling of its parent.
    """
    tree = wbs_parser.parse_text(
        "# t\n- [ ] Parent\n\t- [ ] Child {issue: Issue-5}\n"
    )
    parent = tree["children"][0]
    assert parent["text"] == "Parent"
    assert len(parent["children"]) == 1, "tab-indented child flattened to a sibling"
    child = parent["children"][0]
    assert child["depth"] == 2
    assert child["meta"]["issue"] == "Issue-5"


def test_dependency_edges():
    tree = wbs_parser.parse_file(FIX / "depends.md")
    edges = wbs_parser.dependency_edges(tree)
    assert ("Issue-2", "Issue-1") in edges
    assert ("Issue-3", "Issue-1") in edges
    assert ("Issue-3", "Issue-2") in edges
    assert len(edges) == 3


def test_leaves_enumeration():
    tree = wbs_parser.parse_file(FIX / "nested.md")
    leaves = wbs_parser.leaves(tree)
    issues = sorted(n["meta"]["issue"] for n in leaves)
    assert issues == ["Issue-10", "Issue-11", "Issue-12"]


def test_roundtrip_to_markdown():
    """Parse → render → parse must yield equivalent tree (whitespace allowed)."""
    tree1 = wbs_parser.parse_file(FIX / "simple.md")
    rendered = wbs_parser.render_markdown(tree1)
    assert rendered == (FIX / "simple.md").read_bytes().decode("utf-8")
    import tempfile
    with tempfile.NamedTemporaryFile(
        "w", suffix=".md", delete=False, encoding="utf-8", newline=""
    ) as f:
        f.write(rendered)
        tmp = Path(f.name)
    tree2 = wbs_parser.parse_file(tmp)
    assert json.dumps(_strip_locs(tree1), sort_keys=True) == json.dumps(
        _strip_locs(tree2), sort_keys=True
    )


def _strip_locs(node):
    if isinstance(node, dict):
        return {
            k: _strip_locs(v)
            for k, v in node.items()
            if k not in ("source_line",)
        }
    if isinstance(node, list):
        return [_strip_locs(x) for x in node]
    return node


# #701 — line-local WBS writes
#
# Every variant of preserve.md is built by tests/helpers/wbs_bytes.py, the one
# implementation of the LF/CRLF/no-final-newline conversion (shared with bats).

CRLF = bytes([13, 10]).decode("ascii")


@pytest.fixture
def variants(tmp_path):
    out = {}
    for kind in wbs_bytes.KINDS:
        dst = tmp_path / f"{kind}.md"
        assert wbs_bytes.variant(str(FIX / "preserve.md"), kind, str(dst)) == 0
        out[kind] = dst
    return out


def _walk(tree):
    stack = list(tree["children"])
    while stack:
        node = stack.pop(0)
        yield node
        stack.extend(node["children"])


def _find(tree, text):
    for node in _walk(tree):
        if node["text"] == text:
            return node
    raise AssertionError(f"no node {text!r}")


def _tuples(nodes):
    return [(n["text"], n["meta"], n["state"], n["glyph"], n["depth"]) for n in nodes]


def test_render_reproduces_every_variant_byte_for_byte(variants):
    for kind, p in variants.items():
        tree = wbs_parser.parse_file(p)
        assert wbs_parser.render_markdown(tree).encode("utf-8") == p.read_bytes(), kind
        before = p.read_bytes()
        assert wbs_parser.write_markdown(p, tree) is False, kind
        assert p.read_bytes() == before, kind


def test_glyph_change_rewrites_one_character(variants):
    for kind, p in variants.items():
        src = p.read_bytes().decode("utf-8")
        tree = wbs_parser.parse_file(p)
        leaf = _find(tree, "Leaf A")
        leaf["glyph"] = "~"
        leaf["state"] = "in_progress"
        out = wbs_parser.render_markdown(tree)
        assert len(out) == len(src), kind
        diffs = [i for i, (a, b) in enumerate(zip(src, out)) if a != b]
        assert len(diffs) == 1, kind
        i = diffs[0]
        line_start = src.rfind("\n", 0, i) + 1
        line_end = src.find("\n", i)
        assert "Leaf A" in src[line_start:line_end], kind
        assert src[i] == " ", kind
        assert out[i] == "~", kind


def test_fenced_lines_are_never_nodes():
    tree = wbs_parser.parse_file(FIX / "preserve.md")
    assert "Fenced example" not in [n["text"] for n in wbs_parser.leaves(tree)]
    assert wbs_parser.dependency_edges(tree) == [("Issue-2", "Issue-1")]
    lines = (FIX / "preserve.md").read_bytes().decode("utf-8").splitlines()
    fences = [i + 1 for i, line in enumerate(lines) if line.startswith("```")]
    assert len(fences) == 2
    for node in _walk(tree):
        assert not fences[0] <= node["source_line"] <= fences[1], node["text"]
    t = wbs_parser.parse_text("```\n# not title\n- [ ] x {issue: Issue-5}\n```\n# real\n")
    assert t["title"] == "real"
    assert t["children"] == []


def test_prose_does_not_change_the_tree():
    full = wbs_parser.parse_file(FIX / "preserve.md")
    bare = wbs_parser.parse_file(FIX / "preserve-stripped.md")
    assert _tuples(wbs_parser.leaves(full)) == _tuples(wbs_parser.leaves(bare))
    assert wbs_parser.dependency_edges(full) == wbs_parser.dependency_edges(bare)
    assert [n["text"] for n in full["children"]] == ["Epic one", "Epic two"]
    assert _find(full, "Leaf A")["children"] == []


def test_backtick_info_with_backtick_is_not_a_fence():
    tree = wbs_parser.parse_text("# t\n```x``` inline span\n- [ ] after {issue: Issue-5}\n")
    assert "after" in [n["text"] for n in wbs_parser.leaves(tree)]


def test_unclosed_fence_is_ignored_with_warning(capsys):
    text = "# t\n- [ ] a\n```\n- [ ] b\n"
    tree = wbs_parser.parse_text(text)
    assert [n["text"] for n in wbs_parser.leaves(tree)] == ["a", "b"]
    assert "unclosed code fence at line 3 ignored" in capsys.readouterr().err
    assert wbs_parser.render_markdown(tree) == text


PROBE = "- [ ] probe {issue: Issue-5}"


@pytest.mark.parametrize(
    "body, is_leaf",
    [
        (f"~~~\n{PROBE}\n~~~\n", False),
        (f"````\n```\n{PROBE}\n````\n", False),
        (f"```\n~~~\n{PROBE}\n```\n", False),
        (f"   ```\n{PROBE}\n```\n", False),
        (f"```\n```x\n{PROBE}\n```\n", False),
        (f"```\ncode\n```\n{PROBE}\n", True),
    ],
    ids=["tilde", "shorter-run", "other-char", "indented-opener",
         "closer-with-info", "control-after-fence"],
)
def test_fence_syntax_controls(body, is_leaf):
    tree = wbs_parser.parse_text("# t\n- [ ] anchor\n" + body)
    texts = [n["text"] for n in wbs_parser.leaves(tree)]
    assert "anchor" in texts
    assert ("probe" in texts) is is_leaf


def _new_node(text, depth, meta=None, glyph=" ", children=None):
    return {
        "text": text,
        "state": wbs_parser.STATE_GLYPHS[glyph],
        "glyph": glyph,
        "depth": depth,
        "meta": meta or {},
        "meta_unknown_keys": [],
        "children": children or [],
        "source_line": 0,
    }


def test_inserted_nodes_follow_block_and_eol_rules(variants):
    p = variants["crlf-nofinal"]
    src = p.read_bytes().decode("utf-8")
    tree = wbs_parser.parse_file(p)
    child = _new_node("Issue-7", 2, {"issue": "Issue-7", "est": "?w"})
    tree["children"].append(_new_node("Unassigned", 1, children=[child]))
    anchor = "    Note under the last leaf." + CRLF
    inserted = (
        "- [ ] Unassigned" + CRLF
        + "  - [ ] Issue-7 {issue: Issue-7, est: ?w}" + CRLF
    )
    out = wbs_parser.render_markdown(tree)
    assert out == src.replace(anchor, anchor + inserted)
    assert not out.endswith("\n")

    tree2 = wbs_parser.parse_text("# t\n- [ ] a")
    tree2["children"].append(_new_node("b", 1))
    assert wbs_parser.render_markdown(tree2) == "# t\n- [ ] a\n- [ ] b"


def _shape(tree):
    return [(n["text"], _shape(n)) for n in tree["children"]]


@pytest.mark.parametrize(
    "text",
    [
        "# t\n- [ ] Epic two\n  - [ ] Leaf D {issue: Issue-3}\n"
        "Note not indented\n  - [ ] Leaf E {issue: Issue-4}\n",
        "# t\n- [ ] Epic two\n\n## Sub\n\n  - [ ] Leaf D {issue: Issue-3}\n",
    ],
    ids=["col0-note-between-children", "heading-between-parent-and-child"],
)
def test_insertion_never_reparents_existing_nodes(text):
    """A new node lands after its preceding sibling's whole parsed subtree,
    even when a column-0 line splits that subtree in the source."""
    tree = wbs_parser.parse_text(text)
    child = _new_node("Issue-7", 2, {"issue": "Issue-7", "est": "?w"})
    tree["children"].append(_new_node("Unassigned", 1, children=[child]))
    want = _shape(tree)
    out = wbs_parser.render_markdown(tree)
    assert _shape(wbs_parser.parse_text(out)) == want


def test_new_child_of_an_existing_parent_is_placed_by_its_siblings():
    text = (
        "# t\n- [ ] Unassigned\n  - [x] Issue-5 {issue: Issue-5}\n"
        "    note\n- [ ] Other\n"
    )
    new = "  - [ ] Issue-7 {issue: Issue-7}\n"

    tree = wbs_parser.parse_text(text)
    tree["children"][0]["children"].append(_new_node("Issue-7", 2, {"issue": "Issue-7"}))
    assert wbs_parser.render_markdown(tree) == text.replace("    note\n", "    note\n" + new)

    tree = wbs_parser.parse_text(text)
    tree["children"][0]["children"].insert(0, _new_node("Issue-7", 2, {"issue": "Issue-7"}))
    assert wbs_parser.render_markdown(tree) == text.replace(
        "- [ ] Unassigned\n", "- [ ] Unassigned\n" + new
    )

    childless = "# t\n- [ ] Unassigned\n  note\n- [ ] Other\n"
    tree = wbs_parser.parse_text(childless)
    tree["children"][0]["children"].append(_new_node("Issue-7", 2, {"issue": "Issue-7"}))
    assert wbs_parser.render_markdown(tree) == childless.replace("  note\n", "  note\n" + new)


def test_insert_after_leaf_with_fenced_note():
    # A fence at the leaf's own indent ends the leaf's block (#701), so a new
    # sibling lands before it. Pins `_block_end`'s fence arm, which the
    # order pass (#803) shares.
    text = "# t\n- [ ] E\n  - [ ] a\n  ```\n  - [ ] not a node\n  ```\n"
    tree = wbs_parser.parse_text(text)
    tree["children"][0]["children"].append(_new_node("b", 2, {}))
    assert wbs_parser.render_markdown(tree) == text.replace(
        "  - [ ] a\n", "  - [ ] a\n  - [ ] b\n"
    )


@pytest.mark.parametrize(
    "text",
    ["# t\r\n- [ ] a\n  note\r\n- [ ] b\r", "# t\r- [ ] a\r  note\r- [ ] b\r"],
    ids=["mixed", "cr-only"],
)
def test_each_line_keeps_its_own_terminator(text):
    assert wbs_parser.render_markdown(wbs_parser.parse_text(text)) == text
    tree = wbs_parser.parse_text(text)
    _find(tree, "b")["glyph"] = "x"
    assert wbs_parser.render_markdown(tree) == text.replace("- [ ] b", "- [x] b")


def test_document_render_reflects_title_text_meta_and_removal():
    src = (FIX / "preserve.md").read_bytes().decode("utf-8")

    tree = wbs_parser.parse_text(src)
    _find(tree, "Leaf C")["text"] = "Leaf C2"
    out = wbs_parser.render_markdown(tree)
    assert out == src.replace("  - [x] Leaf C {}\n", "  - [x] Leaf C2\n")

    tree = wbs_parser.parse_text(src)
    tree["children"] = [n for n in tree["children"] if n["text"] != "Epic two"]
    out = wbs_parser.render_document(tree, allow_removals=True)
    expected = src.replace("- [ ] Epic two {est: 2w}\n", "").replace(
        "  - [ ] Leaf D {issue: Issue-3, est: 1w}\n", ""
    )
    assert "    Note under the last leaf.\n" in expected
    assert out == expected

    tree = wbs_parser.parse_text(src)
    tree["title"] = "t2"
    out = wbs_parser.render_markdown(tree)
    assert out == src.replace("#  preserve  WBS\n", "# t2\n")


# #703 — status_src is spliced into the owned line, never regenerated

META_NODES = ["Epic one", "Leaf A", "Leaf B", "Leaf C", "Epic two", "Leaf D"]


def test_status_src_is_known_key():
    tree = wbs_parser.parse_text("# t\n\n- [ ] A {issue: Issue-1, status_src: tracker}\n")
    assert tree["children"][0]["meta_unknown_keys"] == []


def test_status_src_splice_keeps_bytes(variants, tmp_path):
    for kind, p in variants.items():
        for text in META_NODES:
            tree = wbs_parser.parse_file(p)
            node = _find(tree, text)
            node["meta"]["status_src"] = "checklist"
            exp = tmp_path / "expected.md"
            assert wbs_bytes.patch_leaf(str(p), str(exp), text, node["glyph"], "checklist") == 0
            out = wbs_parser.render_markdown(tree).encode("utf-8")
            assert out == exp.read_bytes(), (kind, text)


def test_status_src_splice_with_glyph_change(variants, tmp_path):
    for kind, p in variants.items():
        tree = wbs_parser.parse_file(p)
        node = _find(tree, "Leaf A")
        node["glyph"] = "x"
        node["state"] = "done"
        node["meta"]["status_src"] = "tracker"
        exp = tmp_path / "expected.md"
        assert wbs_bytes.patch_leaf(str(p), str(exp), "Leaf A", "x", "tracker") == 0
        assert wbs_parser.render_markdown(tree).encode("utf-8") == exp.read_bytes(), kind


def test_status_src_splice_reparses_to_the_new_meta(variants):
    for kind, p in variants.items():
        for text in META_NODES:
            tree = wbs_parser.parse_file(p)
            node = _find(tree, text)
            want = dict(node["meta"], status_src="tracker")
            node["meta"]["status_src"] = "tracker"
            again = wbs_parser.parse_text(wbs_parser.render_markdown(tree))
            assert _find(again, text)["meta"] == want, (kind, text)


def test_status_src_replace_value(tmp_path):
    src = "# t\n\n- [ ] A {issue: Issue-1,est:1w ,status_src:  checklist , owner: @me}\n"
    p = tmp_path / "w.md"
    p.write_bytes(src.encode("utf-8"))
    tree = wbs_parser.parse_file(p)
    tree["children"][0]["meta"]["status_src"] = "tracker"
    out = wbs_parser.render_markdown(tree)
    assert out == src.replace("checklist", "tracker")
    exp = tmp_path / "e.md"
    assert wbs_bytes.patch_leaf(str(p), str(exp), "A {", " ", "tracker") == 0
    assert out.encode("utf-8") == exp.read_bytes()


def test_other_meta_change_still_regenerates():
    # #754: `est` is spliced now, so a key outside SPLICED_META_KEYS pins this.
    src = "# t\n\n- [ ] A {issue: Issue-1,owner:@me}\n"
    tree = wbs_parser.parse_text(src)
    tree["children"][0]["meta"]["owner"] = "@you"
    tree["children"][0]["meta"]["status_src"] = "tracker"
    out = wbs_parser.render_markdown(tree)
    assert out == "# t\n\n- [ ] A {issue: Issue-1, owner: @you, status_src: tracker}\n"


# #704 — `mr` is a second owned key: set, replaced or removed in place


def test_mr_is_known_key():
    tree = wbs_parser.parse_text("# t\n\n- [~] A {issue: Issue-1, status_src: mr, mr: open}\n")
    assert tree["children"][0]["meta_unknown_keys"] == []


def test_priority_is_a_known_meta_key():
    # #803: the ordering rule reads `priority`, so it is no longer unknown.
    tree = wbs_parser.parse_text("- [ ] a {priority: P1, x: 1}\n")
    assert tree["children"][0]["meta_unknown_keys"] == ["x"]


def _priority_warning(line, shown):
    return f"line {line}: priority '{shown}' is not P0, P1, P2, P3 or P4; ignored"


def test_malformed_priority_records_a_parse_warning(capsys):
    # #865: the one priority rule runs at parse too; parse records, never prints.
    tree = wbs_parser.parse_text(
        "# T\n"
        "- [ ] E\n"
        "  - [ ] a {issue: A, priority: high}\n"
        "  - [ ] b {issue: B, priority: P9}\n"
        "  - [ ] c {issue: C, priority: P1}\n"
        "  - [ ] d {issue: D, priority: P0}\n"
    )
    e = tree["children"][0]
    a, b, c, d = e["children"]
    assert a["parse_warnings"] == [_priority_warning(3, "high")]
    assert b["parse_warnings"] == [_priority_warning(4, "P9")]
    assert c["parse_warnings"] == []
    assert d["parse_warnings"] == []
    assert e["parse_warnings"] == []
    assert a["meta"] == {"issue": "A", "priority": "high"}
    assert b["meta"] == {"issue": "B", "priority": "P9"}
    assert c["meta"] == {"issue": "C", "priority": "P1"}
    assert d["meta"] == {"issue": "D", "priority": "P0"}
    for node in (e, a, b, c, d):
        assert node["meta_unknown_keys"] == []
    assert capsys.readouterr() == ("", "")


def test_priority_parse_warning_edge_values():
    # Finished and top-level nodes warn too (as `_order` does); an empty value
    # shows as '' and a list value as `[a, b]`.
    tree = wbs_parser.parse_text(
        "- [x] top {priority: P9}\n"
        "  - [-] done {priority: high}\n"
        "  - [ ] empty {priority: }\n"
        "  - [ ] listed {priority: [P1, P2]}\n"
    )
    top = tree["children"][0]
    done, empty, listed = top["children"]
    assert top["parse_warnings"] == [_priority_warning(1, "P9")]
    assert done["parse_warnings"] == [_priority_warning(2, "high")]
    assert empty["parse_warnings"] == [_priority_warning(3, "")]
    assert listed["parse_warnings"] == [_priority_warning(4, "[P1, P2]")]


@pytest.mark.parametrize("meta,want", [
    ({}, (None, None)),
    ({"h": "0"}, (0, None)),
    ({"h": "4"}, (4, None)),
    ({"h": "5"}, (None, "h '5' is not an integer from 0 to 4")),
    ({"h": "03"}, (None, "h '03' is not an integer from 0 to 4")),
    ({"h": "-1"}, (None, "h '-1' is not an integer from 0 to 4")),
    ({"h": "2.5"}, (None, "h '2.5' is not an integer from 0 to 4")),
    ({"h": "high"}, (None, "h 'high' is not an integer from 0 to 4")),
    ({"h": ""}, (None, "h '' is not an integer from 0 to 4")),
    ({"h": ["3"]}, (None, "h '[3]' is not an integer from 0 to 4")),
])
def test_h_value(meta, want):
    # #888: the one `h` rule; portfolio.py's read_h calls it.
    assert wbs_parser.h_value(meta) == want


@pytest.mark.parametrize("entry,want", [
    ("gantry:FR-12", ("gantry", "FR-12")),
    ("FR-12", None),
    ("a:b:c", None),
    (":FR-1", None),
    ("gantry:", None),
    ("gantry:FR 12", None),
    ("-x:FR-1", None),
])
def test_split_namespaced(entry, want):
    # #888: the one `<namespace>:<id>` predicate; split_dep calls it.
    assert wbs_parser.split_namespaced(entry) == want


def _dep(raw, scope, project, issue):
    return {"raw": raw, "scope": scope, "project": project, "issue": issue}


@pytest.mark.parametrize("raw,project,want", [
    ("Issue-8", None, _dep("Issue-8", "local", None, "Issue-8")),
    ("beta:Issue-2", None, _dep("beta:Issue-2", "foreign", "beta", "Issue-2")),
    ("alpha:Issue-9", "alpha", _dep("alpha:Issue-9", "local", "alpha", "Issue-9")),
    ("alpha:Issue-9", None, _dep("alpha:Issue-9", "foreign", "alpha", "Issue-9")),
    ("beta:Issue-2", "alpha", _dep("beta:Issue-2", "foreign", "beta", "Issue-2")),
    (":Issue-1", "alpha", _dep(":Issue-1", "local", "alpha", ":Issue-1")),
    ("a:b:c", "alpha", _dep("a:b:c", "local", "alpha", "a:b:c")),
    ("devagent: Issue-726", "alpha",
     _dep("devagent: Issue-726", "local", "alpha", "devagent: Issue-726")),
    ("https://x", "alpha", _dep("https://x", "local", "alpha", "https://x")),
    ("4.1", "alpha", _dep("4.1", "local", "alpha", "4.1")),
])
def test_split_dep_rule_in_parser(raw, project, want):
    # #887: the one `depends_on` classifier; the portfolio's split_dep wraps it.
    got = wbs_parser.split_dep(raw, project)
    assert got == want
    assert list(got) == ["raw", "scope", "project", "issue"]


def _deps_of(text, **kw):
    """Each top-level node's `depends_on` field, by text (#887)."""
    return {n["text"]: n["depends_on"]
            for n in wbs_parser.parse_text(text, **kw)["children"]}


def test_depends_on_field_scalar_and_list():
    got = _deps_of(
        "- [ ] a {issue: Issue-2, depends_on: devagent:Issue-726}\n"
        "- [ ] b {issue: Issue-3, depends_on: [Issue-1, devagent:Issue-725]}\n"
        '- [ ] c {issue: Issue-4, depends_on: "devagent:Issue-726"}\n')
    one = [_dep("devagent:Issue-726", "foreign", "devagent", "Issue-726")]
    assert got["a"] == one
    assert got["c"] == one
    assert got["b"] == [_dep("Issue-1", "local", None, "Issue-1"),
                        _dep("devagent:Issue-725", "foreign", "devagent", "Issue-725")]


def test_depends_on_field_own_project_prefix():
    text = "- [ ] a {issue: Issue-3, depends_on: [P:Issue-1, Issue-2]}\n"
    assert _deps_of(text, project="P")["a"] == [
        _dep("P:Issue-1", "local", "P", "Issue-1"),
        _dep("Issue-2", "local", "P", "Issue-2")]
    assert _deps_of(text)["a"][0] == _dep("P:Issue-1", "foreign", "P", "Issue-1")


def test_depends_on_field_absent_is_empty():
    got = _deps_of("- [ ] a {issue: Issue-1}\n"
                   "- [ ] b {issue: Issue-2, depends_on: }\n"
                   "- [ ] c {issue: Issue-3, depends_on: []}\n")
    assert got == {"a": [], "b": [], "c": []}


def test_parse_file_passes_project(tmp_path):
    text = "# t\n\n- [ ] a {issue: Issue-3, depends_on: [P:Issue-1, Q:Issue-2]}\n"
    p = tmp_path / "WBS.md"
    p.write_text(text, encoding="utf-8")
    got = wbs_parser.parse_file(p, project="P")["children"][0]["depends_on"]
    assert got == wbs_parser.parse_text(text, project="P")["children"][0]["depends_on"]
    assert got[0]["scope"] == "local"


def test_depends_on_field_matches_portfolio():
    # A WIRING pin (#887): both sides share split_dep, so this catches only a
    # resolved-stripping or project-passing slip. The hand-written literals
    # above are the independent check of the classification.
    spec = importlib.util.spec_from_file_location(
        "portfolio_for_parser_tests", REPO / "scripts" / "lib" / "portfolio.py")
    pf = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = pf  # dataclasses resolve their module by name
    spec.loader.exec_module(pf)
    text = (REPO / "tests" / "fixtures" / "portfolio" / "multi" / "alpha"
            / "WBS.md").read_text(encoding="utf-8")
    scopes = []
    for node in _walk(wbs_parser.parse_text(text, project="alpha")):
        want = [{k: v for k, v in d.items() if k != "resolved"}
                for d in pf.node_deps(node["meta"], "alpha")]
        assert node["depends_on"] == want, node["text"]
        scopes += [(d["scope"], d["raw"] != d["issue"]) for d in want]
    assert ("foreign", True) in scopes
    assert ("local", True) in scopes  # alpha:Issue-1, the own prefix


def _assigns_named(source, name):
    """Module-level assignments to `name`, plain or annotated (#890)."""
    n_found = 0
    for n in ast.parse(source).body:
        targets = (n.targets if isinstance(n, ast.Assign)
                   else [n.target] if isinstance(n, ast.AnnAssign) else [])
        n_found += sum(1 for t in targets if isinstance(t, ast.Name) and t.id == name)
    return n_found


def test_h_rule_has_one_home():
    # Belt-and-braces (#888): portfolio's monkeypatch delegation tests are the
    # real proof; this goes blind on a rename. Planted control first.
    assert _assigns_named("H" + "_RE = 1\n", "H_RE") == 1
    hits = {p.name: _assigns_named(p.read_text(encoding="utf-8"), "H_RE")
            for p in sorted((REPO / "scripts" / "lib").glob("*.py"))}
    assert {k: v for k, v in hits.items() if v} == {"wbs-parser.py": 1}


def _token_literals(source, tokens):
    """str constants in `source` equal to a model token (#890 one-home scan)."""
    return [n.value for n in ast.walk(ast.parse(source))
            if isinstance(n, ast.Constant) and isinstance(n.value, str)
            and n.value in tokens]


def test_model_tokens_have_one_home():
    # #890: MODEL_TOKENS is assigned once, in wbs-parser.py, and no
    # scripts/lib/*.py holds a token literal (the list lives in flags.sh).
    # Planted controls first: an annotated copy counts, a literal is flagged.
    assert _assigns_named("MODEL" + "_TOKENS: tuple = ('x',)\n", "MODEL_TOKENS") == 1
    assert _token_literals('X = "hai' + 'ku"\n', wbs_parser.MODEL_TOKENS) == ["haiku"]
    libs = sorted((REPO / "scripts" / "lib").glob("*.py"))
    hits = {p.name: _assigns_named(p.read_text(encoding="utf-8"), "MODEL_TOKENS")
            for p in libs}
    assert {k: v for k, v in hits.items() if v} == {"wbs-parser.py": 1}
    lits = {p.name: _token_literals(p.read_text(encoding="utf-8"), wbs_parser.MODEL_TOKENS)
            for p in libs}
    assert {k: v for k, v in lits.items() if v} == {}


_ALLOW = "model_token_allowlist() {{ printf '{}'; }}"


def test_read_model_tokens_planted():
    # #890: the real reader on planted flags.sh texts (D1, Improve B7).
    one = "x=1\n" + _ALLOW.format("aa bb") + "\n"
    assert wbs_parser.read_model_tokens(one) == ("aa", "bb")
    with pytest.raises(ValueError, match="found 0"):
        wbs_parser.read_model_tokens("x=1\n")
    with pytest.raises(ValueError, match="found 2"):
        wbs_parser.read_model_tokens(one + one)
    # the column-0 anchor: an indented definition does not count
    with pytest.raises(ValueError, match="found 0"):
        wbs_parser.read_model_tokens("  " + _ALLOW.format("aa") + "\n")
    with pytest.raises(ValueError, match="is empty"):
        wbs_parser.read_model_tokens(_ALLOW.format(" ") + "\n")
    assert wbs_parser.MODEL_TOKENS == wbs_parser.read_model_tokens(
        wbs_parser.FLAGS_SH.read_text(encoding="utf-8"))
    assert len(wbs_parser.MODEL_TOKENS) >= 1


def test_thinking_checking_are_known_meta_keys():
    # #890 AC1: known keys, values as written, byte-for-byte round trip;
    # either key may appear alone.
    text = ("- [ ] a {issue: I-1, thinking: opus, checking: fable}\n"
            "- [ ] b {thinking: inherit}\n")
    tree = wbs_parser.parse_text(text)
    a, b = tree["children"]
    assert a["meta"] == {"issue": "I-1", "thinking": "opus", "checking": "fable"}
    assert b["meta"] == {"thinking": "inherit"}
    for node in (a, b):
        assert node["meta_unknown_keys"] == []
        assert node["parse_warnings"] == []
    assert wbs_parser.render_markdown(tree) == text


_TOKS = "sonnet opus haiku fable inherit"


def _model_warning(key, shown):
    return f"line 1: {key} '{shown}' is not one of: {_TOKS}"


@pytest.mark.parametrize("body,key,value,want", [
    # AC rows (the literal lines of the issue)
    ("thinking: gpt", "thinking", "gpt",
     ["line 1: thinking 'gpt' is not one of: sonnet opus haiku fable inherit"]),
    ("checking: [opus, fable]", "checking", ["opus", "fable"],
     ["line 1: checking '[opus, fable]' is not one of: sonnet opus haiku fable inherit"]),
    ("thinking: opus/fable", "thinking", "opus/fable",
     ["line 1: thinking 'opus/fable' is not one of: sonnet opus haiku fable inherit"]),
    # extra malformed rows (D7: case-sensitive, as written)
    ("thinking: ", "thinking", "", [_model_warning("thinking", "")]),
    ("thinking: Opus", "thinking", "Opus", [_model_warning("thinking", "Opus")]),
    ("checking: [opus]", "checking", ["opus"], [_model_warning("checking", "[opus]")]),
    # controls: every token, and a quoted token
    ("thinking: sonnet", "thinking", "sonnet", []),
    ("checking: opus", "checking", "opus", []),
    ("thinking: haiku", "thinking", "haiku", []),
    ("checking: fable", "checking", "fable", []),
    ("thinking: inherit", "thinking", "inherit", []),
    ('thinking: "opus"', "thinking", "opus", []),
])
def test_model_key_parse_warnings(body, key, value, want):
    node = wbs_parser.parse_text(f"- [ ] a {{issue: I-1, {body}}}\n")["children"][0]
    assert node["parse_warnings"] == want
    assert node["meta"][key] == value
    assert node["meta_unknown_keys"] == []


@pytest.mark.parametrize("meta,key,want", [
    ({}, "thinking", (None, None)),
    ({"checking": "opus"}, "thinking", (None, None)),
    ({"thinking": "opus"}, "thinking", ("opus", None)),
    ({"checking": "inherit"}, "checking", ("inherit", None)),
    ({"thinking": "gpt"}, "thinking", (None, f"thinking 'gpt' is not one of: {_TOKS}")),
    ({"thinking": "Opus"}, "thinking", (None, f"thinking 'Opus' is not one of: {_TOKS}")),
    ({"checking": ""}, "checking", (None, f"checking '' is not one of: {_TOKS}")),
    ({"checking": ["opus"]}, "checking",
     (None, f"checking '[opus]' is not one of: {_TOKS}")),
])
def test_model_value(meta, key, want):
    # #890: the one model-key rule; portfolio.py calls it.
    assert wbs_parser.model_value(meta, key) == want


# --- #1146: the `platform` key ------------------------------------------------

_PLATFORM_TAIL = "is not windows, linux or macos, or a [list] of distinct ones"


def _platform_warning(shown):
    return f"platform '{shown}' {_PLATFORM_TAIL}"


@pytest.mark.parametrize("meta,want", [
    ({}, (None, None)),
    ({"platform": "windows"}, (["windows"], None)),
    ({"platform": "linux"}, (["linux"], None)),
    ({"platform": "macos"}, (["macos"], None)),
    ({"platform": ["linux"]}, (["linux"], None)),
    ({"platform": ["windows", "linux"]}, (["windows", "linux"], None)),
    ({"platform": ["macos", "windows", "linux"]}, (["macos", "windows", "linux"], None)),
    ({"platform": "Linux"}, (None, _platform_warning("Linux"))),
    ({"platform": "ubuntu"}, (None, _platform_warning("ubuntu"))),
    ({"platform": []}, (None, _platform_warning("[]"))),
    ({"platform": ["linux", "linux"]}, (None, _platform_warning("[linux, linux]"))),
    ({"platform": ["windows", "ubuntu"]}, (None, _platform_warning("[windows, ubuntu]"))),
    ({"platform": ""}, (None, _platform_warning(""))),
    # the unclosed-bracket shape (`[windows, linux`), not the unbracketed one
    ({"platform": "windows, linux"}, (None, _platform_warning("windows, linux"))),
])
def test_platform_value(meta, want):
    # #1146: the one platform rule; a reader of meta.platform copies it.
    assert wbs_parser.platform_value(meta) == want


@pytest.mark.parametrize("v", [3, None, {"a": 1}, ["linux", 3], [["linux"]]])
def test_platform_value_hostile_types_warn_and_never_raise(v):
    got, warning = wbs_parser.platform_value({"platform": v})
    assert got is None
    assert warning.startswith("platform '")
    assert warning.endswith(_PLATFORM_TAIL)


def test_platform_value_returns_a_fresh_list():
    for v in ("linux", ["windows", "linux"]):
        meta = {"platform": v}
        got, _ = wbs_parser.platform_value(meta)
        got.append("macos")
        assert meta == {"platform": v}


def test_platform_values_and_warning_pinned():
    assert wbs_parser.PLATFORM_VALUES == ("windows", "linux", "macos")
    assert wbs_parser.PLATFORM_WARNING == (
        "platform '{}' is not windows, linux or macos, or a [list] of distinct ones")


@pytest.mark.parametrize("body,value,want", [
    # AC1: legal (only meta_unknown_keys is red at HEAD)
    ("platform: windows", "windows", []),
    ("platform: linux", "linux", []),
    ("platform: macos", "macos", []),
    ("platform: [linux]", ["linux"], []),
    ("platform: [windows, linux]", ["windows", "linux"], []),
    ('platform: "linux"', "linux", []),
    # AC2: malformed
    ("platform: Linux", "Linux", ["line 1: " + _platform_warning("Linux")]),
    ("platform: ubuntu", "ubuntu", ["line 1: " + _platform_warning("ubuntu")]),
    ("platform: []", [], ["line 1: " + _platform_warning("[]")]),
    ("platform: [linux, linux]", ["linux", "linux"],
     ["line 1: " + _platform_warning("[linux, linux]")]),
    ("platform: [windows, ubuntu]", ["windows", "ubuntu"],
     ["line 1: " + _platform_warning("[windows, ubuntu]")]),
    ("platform: ", "", ["line 1: " + _platform_warning("")]),
])
def test_platform_parse_warnings(body, value, want):
    node = wbs_parser.parse_text(f"- [ ] a {{issue: I-1, {body}}}\n")["children"][0]
    assert node["parse_warnings"] == want
    assert node["meta"]["platform"] == value
    assert node["meta_unknown_keys"] == []


def test_platform_on_a_parent_row_warns_and_is_not_inherited():
    # AC3: the key describes its own row; a child inherits nothing.
    tree = wbs_parser.parse_text("- [ ] Root {platform: Linux}\n  - [ ] c {issue: I-1}\n")
    root = tree["children"][0]
    child = root["children"][0]
    assert root["parse_warnings"] == ["line 1: " + _platform_warning("Linux")]
    assert child["parse_warnings"] == []
    assert "platform" not in child["meta"]
    assert wbs_parser.platform_value(child["meta"]) == (None, None)


def test_platform_round_trips_byte_for_byte():
    text = (
        "- [ ] Root {platform: macos}\n"
        "  - [ ] a {issue: I-1, platform: [windows, linux]}\n"
        "  - [ ] b {issue: I-2, platform: Linux}\n"
    )
    assert wbs_parser.render_markdown(wbs_parser.parse_text(text)) == text


def test_swallowed_platform_key_is_diagnosed():
    # AC6, parser leg: must-trip, then the must-not-trip control.
    assert wbs_parser.diagnose_text("- [ ] A {h: 2 platform:linux}\n")["meta_problems"] == [
        (1, wbs_parser.META_UNREADABLE,
         "'h' value holds 'platform:'; a ',' may be missing and the next pair "
         "read as its value")]
    assert wbs_parser.diagnose_text("- [ ] A {h: 2, platform: linux}\n")["meta_problems"] == []


def test_unbracketed_platform_list_reads_as_its_first_value():
    # Spec §13.1: an unbracketed `windows, linux` reads as `windows`, with no
    # parse warning; only diagnose_text (the portfolio) reports the dropped value.
    text = "- [ ] a {issue: I-1, platform: windows, linux}\n"
    node = wbs_parser.parse_text(text)["children"][0]
    assert node["meta"]["platform"] == "windows"
    assert node["parse_warnings"] == []
    assert wbs_parser.diagnose_text(text)["meta_problems"] == [
        (1, wbs_parser.META_UNREADABLE, "'linux' has no ':' and is dropped")]


def test_module_docstring_names_platform_api():
    doc = " ".join(wbs_parser.__doc__.split())
    assert "`platform_value`" in doc
    assert "`PLATFORM_VALUES`" in doc
    model = doc.index("(`model_value`; #890)")
    platform = doc.index("(`platform_value`; #1146)")
    dep = doc.index("`depends_on` entry holding")
    assert model < platform < dep


# --- #1156: the `uname -s` mapping -------------------------------------------

@pytest.mark.parametrize("token,want", [
    ("Linux", "linux"),
    ("Darwin", "macos"),
    ("MINGW64_NT-10.0", "windows"),
    ("MSYS_NT-10.0", "windows"),
    ("CYGWIN_NT-10.0", "windows"),
    ("FreeBSD", None),
], ids=["Linux", "Darwin", "MINGW64", "MSYS", "CYGWIN", "unknown"])
def test_uname_platform_maps_each_row(token, want):
    assert wbs_parser.uname_platform(token) == want


@pytest.mark.parametrize("token,want", [
    ("", None), ("(unknown)", None), ("linux", None), ("LINUX", None),
    ("Linux2", None), ("XMINGW64", None), ("darwin", None),
    ("MINGW32_NT-6.1", "windows"),
])
def test_uname_platform_edges(token, want):
    assert wbs_parser.uname_platform(token) == want


def test_uname_platform_values_are_platform_values():
    tokens = ["Linux", "Darwin", "MINGW64_NT-10.0", "MSYS_NT-10.0", "CYGWIN_NT-10.0",
              "FreeBSD", "", "(unknown)", "MINGW32_NT-6.1"]
    got = {wbs_parser.uname_platform(t) for t in tokens} - {None}
    assert got == set(wbs_parser.PLATFORM_VALUES)


def test_uname_platform_in_module_docstring():
    doc = " ".join(wbs_parser.__doc__.split())
    assert "`uname_platform`" in doc


_PARITY_TOKENS = ["Linux", "Darwin", "MINGW64_NT-10.0", "MSYS_NT-10.0", "CYGWIN_NT-10.0",
                  "FreeBSD", "MINGW32_NT-6.1", "linux", "(unknown)", ""]


def test_uname_platform_windows_parity_with_launch_target():
    # The Windows rule launch-target.sh refuses on, copied from its `case` (#1154);
    # the test also checks that copy is still the one in the script.
    rule = "MINGW*|MSYS*|CYGWIN*)"
    assert rule in (REPO / "scripts" / "launch-target.sh").read_text(encoding="utf-8")
    script = f'case "$1" in {rule} echo w;; *) echo -;; esac'
    for t in _PARITY_TOKENS:
        bash = subprocess.run(["bash", "-c", script, "x", t], capture_output=True,
                              text=True, check=True).stdout.strip()
        assert (wbs_parser.uname_platform(t) == "windows") == (bash == "w"), t


def test_satisfies_objective_h_are_known_meta_keys():
    # #888: known keys, values as written, byte-for-byte round trip.
    text = (
        "- [ ] Traced A {issue: I-1, satisfies: [gantry:FR-1, gantry:QA-2], "
        "objective: gantry:FR-1, h: 3}\n"
        "- [ ] Traced B {issue: I-2, satisfies: gantry:QA-2, "
        "objective: [gantry:QA-2], h: \"0\"}\n"
    )
    tree = wbs_parser.parse_text(text)
    a, b = tree["children"]
    assert a["meta"] == {"issue": "I-1", "satisfies": ["gantry:FR-1", "gantry:QA-2"],
                         "objective": "gantry:FR-1", "h": "3"}
    assert b["meta"] == {"issue": "I-2", "satisfies": "gantry:QA-2",
                         "objective": ["gantry:QA-2"], "h": "0"}
    for node in (a, b):
        assert node["meta_unknown_keys"] == []
        assert node["parse_warnings"] == []
    assert wbs_parser.render_markdown(tree) == text


def _entry_warning(key, entry):
    return f"line 1: {key} entry '{entry}' is not <namespace>:<id>"


@pytest.mark.parametrize("body,key,value,want", [
    ("satisfies: FR-12", "satisfies", "FR-12", [_entry_warning("satisfies", "FR-12")]),
    ("satisfies: a:b:c", "satisfies", "a:b:c", [_entry_warning("satisfies", "a:b:c")]),
    ("satisfies: :FR-1", "satisfies", ":FR-1", [_entry_warning("satisfies", ":FR-1")]),
    ("satisfies: [gantry:FR 12]", "satisfies", ["gantry:FR 12"],
     [_entry_warning("satisfies", "gantry:FR 12")]),
    ("objective: FR 12", "objective", "FR 12", [_entry_warning("objective", "FR 12")]),
    ("satisfies: [gantry:FR-1, bad]", "satisfies", ["gantry:FR-1", "bad"],
     [_entry_warning("satisfies", "bad")]),
    ("objective: [gantry:FR-1, bad]", "objective", ["gantry:FR-1", "bad"],
     [_entry_warning("objective", "bad")]),
    # dedupe per (key, entry) within a node, first-occurrence order
    ("satisfies: [bad, bad]", "satisfies", ["bad", "bad"],
     [_entry_warning("satisfies", "bad")]),
    # an empty value has no entries (as_list), so no warning
    ("satisfies: ", "satisfies", "", []),
    ("objective: ", "objective", "", []),
    # green controls
    ("satisfies: []", "satisfies", [], []),
    ("objective: gantry:FR-1", "objective", "gantry:FR-1", []),
    ("satisfies: [gantry:FR-1, gantry:QA-2]", "satisfies",
     ["gantry:FR-1", "gantry:QA-2"], []),
])
def test_namespaced_entry_warnings(body, key, value, want):
    node = wbs_parser.parse_text(f"- [ ] a {{issue: I-1, {body}}}\n")["children"][0]
    assert node["parse_warnings"] == want
    assert node["meta_unknown_keys"] == []
    assert node["meta"][key] == value


@pytest.mark.parametrize("body,value,want", [
    ("h: 5", "5", ["line 1: h '5' is not an integer from 0 to 4"]),
    ("h: -1", "-1", ["line 1: h '-1' is not an integer from 0 to 4"]),
    ("h: 2.5", "2.5", ["line 1: h '2.5' is not an integer from 0 to 4"]),
    ("h: high", "high", ["line 1: h 'high' is not an integer from 0 to 4"]),
    ("h: [3]", ["3"], ["line 1: h '[3]' is not an integer from 0 to 4"]),
    ("h: ", "", ["line 1: h '' is not an integer from 0 to 4"]),
    ("h: 0", "0", []),
    ("h: 4", "4", []),
    ('h: "3"', "3", []),
])
def test_h_parse_warnings(body, value, want):
    node = wbs_parser.parse_text(f"- [ ] a {{issue: I-1, {body}}}\n")["children"][0]
    assert node["parse_warnings"] == want
    assert node["meta"]["h"] == value
    assert node["meta_unknown_keys"] == []


def _dep_warning(entry):
    return (f"line 1: depends_on entry '{entry}' holds ':' but is not "
            "<project>:<issue>; read as a local id")


@pytest.mark.parametrize("body,warned", [
    ("depends_on: [devagent: Issue-726]", ["devagent: Issue-726"]),
    ("depends_on: devagent: Issue-726", ["devagent: Issue-726"]),
    ("depends_on: https://x", ["https://x"]),
    ("depends_on: a:b:c", ["a:b:c"]),
    ("depends_on: :Issue-1", [":Issue-1"]),
    # Grammar errors, not prefixes: the warning asserts no cause.
    ("depends_on: [Issue-1, est: 1w", ["Issue-1, est: 1w"]),
    ("depends_on: Issue-1 est: 1w", ["Issue-1 est: 1w"]),
    ("depends_on: [a:b:c, a:b:c]", ["a:b:c"]),
    ("depends_on: [Issue-1, a:b:c, devagent:Issue-725]", ["a:b:c"]),
    ("depends_on: devagent:Issue-726", []),
    ("depends_on: Issue-1", []),
    ("depends_on: Issue-Fork-134", []),
    ("depends_on: 4.1", []),
    ("depends_on: [Issue-1, devagent:Issue-725]", []),
])
@pytest.mark.parametrize("project", [None, "devagent"])
def test_dep_prefix_warnings(body, warned, project):
    # #887; the project argument changes no warning
    # (test_dep_prefix_warning_ignores_project's leg).
    node = wbs_parser.parse_text(f"- [ ] a {{issue: I-1, {body}}}\n",
                                 project=project)["children"][0]
    assert node["parse_warnings"] == [_dep_warning(e) for e in warned]
    assert not any("prefix" in w for w in node["parse_warnings"])
    for e in warned:
        dep = next(d for d in node["depends_on"] if d["raw"] == e)
        assert (dep["scope"], dep["issue"]) == ("local", e)


def test_parse_warning_check_order(capsys):
    # The check order is fixed (priority, satisfies, objective, h,
    # thinking, checking; #890; platform, #1146; depends_on, #887) whatever
    # the key order on the line.
    node = wbs_parser.parse_text(
        "- [ ] a {platform: ubuntu, h: 9, objective: [x], satisfies: [y, gantry:FR-1, z], "
        "depends_on: [x:y:z], checking: y, thinking: x, priority: high}\n"
    )["children"][0]
    assert node["parse_warnings"] == [
        _priority_warning(1, "high"),
        _entry_warning("satisfies", "y"),
        _entry_warning("satisfies", "z"),
        _entry_warning("objective", "x"),
        "line 1: h '9' is not an integer from 0 to 4",
        _model_warning("thinking", "x"),
        _model_warning("checking", "y"),
        "line 1: " + _platform_warning("ubuntu"),
        _dep_warning("x:y:z"),
    ]
    assert capsys.readouterr() == ("", "")


def _template_keys(text):
    """The key set a template's `> Recognized keys (v1): ` line claims."""
    prefix = "> Recognized keys (v1): "
    line = next(ln for ln in text.splitlines() if ln.startswith(prefix))
    return set(line[len(prefix):].strip().split(", "))


TEMPLATE = REPO / "templates" / "wbs_template.md"
SPEC = REPO / "docs" / "specs" / "2026-05-19-devagent-plugin-design.md"


def _spec_131(text):
    return text[text.index("### 13.1 "):text.index("### 13.2 ")]


def _spec_keys(text):
    """The backticked key set spec §13.1 claims, between `Recognized keys
    (v1):` and `Unrecognized keys`."""
    s131 = _spec_131(text)
    claim = s131[s131.index("Recognized keys (v1):"):s131.index("Unrecognized keys")]
    return set(re.findall(r"`([^`]+)`", claim))


def test_documented_key_lists_match_known_meta_keys():
    # #888: derived from the claim, not hand-copied.
    template = TEMPLATE.read_text(encoding="utf-8")
    spec = SPEC.read_text(encoding="utf-8")
    t_keys, s_keys = _template_keys(template), _spec_keys(spec)
    assert len(t_keys) == len(s_keys) == 20
    assert "tok" in t_keys
    assert "platform" in t_keys and "platform" in s_keys
    assert t_keys == wbs_parser.KNOWN_META_KEYS
    assert s_keys == wbs_parser.KNOWN_META_KEYS
    # planted control: the same extractor sees a missing key
    planted = "> Recognized keys (v1): " + ", ".join(
        sorted(wbs_parser.KNOWN_META_KEYS - {"thinking"})) + "\n"
    assert _template_keys(planted) != wbs_parser.KNOWN_META_KEYS


def test_collect_parse_warnings_in_line_order():
    tree = wbs_parser.parse_text(
        "- [ ] r\n"
        "  - [ ] s\n"
        "    - [ ] deep {priority: d3}\n"
        "- [ ] top {priority: d1}\n"
        "  - [ ] mid {priority: d2}\n"
    )
    # A hand-built node (wbs update / wbs import) has no field: it adds nothing.
    tree["children"][0]["children"].append(
        {"text": "hand", "children": [], "meta": {"priority": "zz"}})
    assert wbs_parser.collect_parse_warnings(tree) == [
        _priority_warning(3, "d3"),
        _priority_warning(4, "d1"),
        _priority_warning(5, "d2"),
    ]


def test_mr_splice_add_with_status_src(variants):
    for kind, p in variants.items():
        src = p.read_bytes()
        tree = wbs_parser.parse_file(p)
        node = _find(tree, "Leaf A")
        node["glyph"], node["state"] = "~", "in_progress"
        node["meta"]["status_src"] = "mr"
        node["meta"]["mr"] = "open"
        want = src.replace(b"- [ ] Leaf A {issue: Issue-1,est:1w}",
                           b"- [~] Leaf A {issue: Issue-1,est:1w, status_src: mr, mr: open}")
        assert want != src, kind
        assert wbs_parser.render_markdown(tree).encode("utf-8") == want, kind


def _one(src, edit):
    tree = wbs_parser.parse_text(src)
    edit(tree["children"][0]["meta"])
    return wbs_parser.render_markdown(tree)


def test_mr_splice_replace_and_remove_compact():
    src = "# t\n\n- [~] A {issue: Issue-1,est:1w,mr:open}\n"
    assert _one(src, lambda m: m.update(mr="merged")) == src.replace("mr:open", "mr:merged")
    assert _one(src, lambda m: m.pop("mr")) == "# t\n\n- [~] A {issue: Issue-1,est:1w}\n"


def test_mr_remove_first_and_only_key():
    assert _one("# t\n\n- [ ] A {mr: open, issue: Issue-1}\n", lambda m: m.pop("mr")) == \
        "# t\n\n- [ ] A {issue: Issue-1}\n"
    assert _one("# t\n\n- [ ] A {mr: open}\n", lambda m: m.pop("mr")) == "# t\n\n- [ ] A {}\n"


def test_mr_and_status_src_removed_together():
    src = "# t\n\n- [~] A {issue: Issue-1, est: 1w, status_src: mr, mr: open}  " + CRLF
    out = _one(src, lambda m: (m.pop("mr"), m.pop("status_src")))
    assert out == "# t\n\n- [~] A {issue: Issue-1, est: 1w}  " + CRLF


def test_owned_change_with_other_meta_change_regenerates():
    src = "# t\n\n- [ ] A {issue: Issue-1,owner:@me,mr:open}\n"
    out = _one(src, lambda m: (m.pop("mr"), m.update(owner="@you")))
    assert out == "# t\n\n- [ ] A {issue: Issue-1, owner: @you}\n"


# #789: quote-led meta values round-trip
@pytest.mark.parametrize(
    "v,rendered",
    [
        ("'x", "{k: \"'x\"}"),
        ('"x', "{k: '\"x'}"),
        ('a "b", c', "{k: 'a \"b\", c'}"),
        ("x'", "{k: x'}"),
        ("@a b", "{k: @a b}"),
        ("", "{k: }"),
    ],
    ids=["sq-led", "dq-led", "dq-comma", "sq-trailing", "at-space", "empty"],
)
def test_render_meta_quote_led_values_round_trip(v, rendered):
    assert wbs_parser._render_meta({"k": v}) == rendered
    assert wbs_parser.parse_text(f"- [ ] n {rendered}\n")["children"][0]["meta"] == {"k": v}


def test_regenerated_line_keeps_a_quote_led_hand_value():
    src = "# t\n\n- [ ] Rel {milestone: \"'v1'\", status_src: tracker}\n"
    tree = wbs_parser.parse_text(src)
    node = tree["children"][0]
    assert node["meta"] == {"milestone": "'v1'", "status_src": "tracker"}
    node["text"] = "Release"
    out = wbs_parser.render_markdown(tree)
    assert out == "# t\n\n- [ ] Release {milestone: \"'v1'\", status_src: tracker}\n"


def test_tree_without_source_text_renders_v1():
    tree = wbs_parser.parse_file(FIX / "simple.md")
    tree.pop("source_text", None)
    assert wbs_parser.render_markdown(tree) == (
        "# test WBS\n"
        "\n"
        "- [ ] Top {est: 2w, milestone: M1, owner: @me}\n"
        "  - [x] Leaf A {issue: Issue-1, est: 1w}\n"
        "  - [ ] Leaf B {issue: Issue-2, est: 1w}\n"
    )


NODE_KEYS = {
    "text", "state", "glyph", "depth", "meta", "meta_unknown_keys",
    "children", "source_line", "parse_warnings", "depends_on",
}


def test_parse_cli_json_is_additive_and_render_cli_roundtrips(variants, tmp_path):
    p = variants["crlf"]
    parser = str(REPO / "scripts" / "lib" / "wbs-parser.py")
    res = subprocess.run(
        [sys.executable, parser, "parse", str(p)], capture_output=True, check=True
    )
    tree = json.loads(res.stdout.decode("utf-8"))
    assert set(tree) == {"title", "children", "source_text", "exclusions",
                         "exclusion_warnings", "scopes"}
    for node in _walk(tree):
        assert set(node) == NODE_KEYS, node["text"]
    j = tmp_path / "tree.json"
    j.write_bytes(res.stdout)
    res = subprocess.run(
        [sys.executable, parser, "render", str(j)], capture_output=True, check=True
    )
    assert res.stdout == p.read_bytes()


# #764 — the document render refuses removals, moves and reorders

W_MD = (
    "# W\n\nProse.\n\n- [ ] A {issue: Issue-1}\n"
    "  - [ ] A1 {issue: Issue-2}\n- [ ] B {issue: Issue-3}\n"
)
MOVED = "moved; moving or reordering nodes is not supported"


def _w(tmp_path):
    p = tmp_path / "w.md"
    p.write_bytes(W_MD.encode("utf-8"))
    return p


def test_write_markdown_refuses_a_filtered_tree(tmp_path):
    p = _w(tmp_path)
    tree = wbs_parser.parse_file(p)
    tree["children"] = tree["children"][:1]
    with pytest.raises(ValueError, match=re.escape("w.md line 7: node 'B' is not in the tree")):
        wbs_parser.write_markdown(p, tree)
    assert p.read_bytes() == W_MD.encode("utf-8")


def test_render_document_removal_needs_allow_removals():
    tree = wbs_parser.parse_text(W_MD)
    tree["children"] = tree["children"][:1]
    with pytest.raises(ValueError, match=re.escape("line 7: node 'B' is not in the tree")):
        wbs_parser.render_document(tree)
    out = wbs_parser.render_document(tree, allow_removals=True)
    assert out == W_MD.replace("- [ ] B {issue: Issue-3}\n", "")


def _b_under_a(depth):
    tree = wbs_parser.parse_text(W_MD)
    b = tree["children"].pop()
    b["depth"] = depth
    tree["children"][0]["children"].append(b)
    return tree


@pytest.mark.parametrize("depth", [2, 1], ids=["new-depth", "same-depth"])
def test_reparent_is_refused(depth):
    with pytest.raises(ValueError, match=re.escape(f"line 7: node 'B' {MOVED}")):
        wbs_parser.render_markdown(_b_under_a(depth))


def test_depth_change_alone_is_refused():
    tree = wbs_parser.parse_text(W_MD)
    tree["children"][1]["depth"] = 2
    with pytest.raises(ValueError, match=re.escape(f"line 7: node 'B' {MOVED}")):
        wbs_parser.render_markdown(tree)


def test_reorder_is_refused():
    tree = wbs_parser.parse_text(W_MD)
    tree["children"].reverse()
    with pytest.raises(ValueError, match=re.escape(f"line 5: node 'A' {MOVED}")):
        wbs_parser.render_markdown(tree)


def test_nested_reorder_is_refused():
    tree = wbs_parser.parse_file(FIX / "preserve.md")
    tree["children"][0]["children"].reverse()
    with pytest.raises(ValueError, match=re.escape(f"line 15: node 'Leaf A' {MOVED}")):
        wbs_parser.render_markdown(tree)


def test_move_under_a_new_node_is_refused():
    """`claim()` never descends into a new node, so B's line is unowned; the
    refusal must not read that as a removal that `allow_removals` permits."""
    tree = wbs_parser.parse_text(W_MD)
    b = tree["children"].pop()
    b["depth"] = 2
    tree["children"].append(_new_node("N", 1, children=[b]))
    with pytest.raises(ValueError, match=re.escape(f"line 7: node 'B' {MOVED}")):
        wbs_parser.render_markdown(tree)
    with pytest.raises(ValueError, match=re.escape(f"line 7: node 'B' {MOVED}")):
        wbs_parser.render_document(tree, allow_removals=True)


def test_new_node_among_owned_siblings_is_not_a_reorder():
    tree = wbs_parser.parse_text(W_MD)
    tree["children"].insert(1, _new_node("N", 1))
    want = W_MD.replace("  - [ ] A1 {issue: Issue-2}\n", "  - [ ] A1 {issue: Issue-2}\n- [ ] N\n")
    assert wbs_parser.render_markdown(tree) == want
    assert wbs_parser.render_document(tree) == want


def test_owned_edits_still_render_after_the_checks():
    line = "- [ ] B {issue: Issue-3}"
    cases = [
        (lambda b: b.update(glyph="x", state="done"), "- [x] B {issue: Issue-3}"),
        (lambda b: b.update(text="B2"), "- [ ] B2 {issue: Issue-3}"),
        (lambda b: b["meta"].update(status_src="tracker"),
         "- [ ] B {issue: Issue-3, status_src: tracker}"),
    ]
    for edit, want in cases:
        tree = wbs_parser.parse_text(W_MD)
        edit(tree["children"][1])
        assert wbs_parser.render_markdown(tree) == W_MD.replace(line, want), want
        assert wbs_parser.render_document(tree) == W_MD.replace(line, want), want


def test_render_document_requires_source_text():
    tree = wbs_parser.parse_text(W_MD)
    tree.pop("source_text")
    with pytest.raises(ValueError, match=re.escape("render_document: the tree has no source_text")):
        wbs_parser.render_document(tree)


INSERTION_TEXTS = [
    "# t\n- [ ] Epic two\n  - [ ] Leaf D {issue: Issue-3}\n"
    "Note not indented\n  - [ ] Leaf E {issue: Issue-4}\n",
    "# t\n- [ ] Epic two\n\n## Sub\n\n  - [ ] Leaf D {issue: Issue-3}\n",
]


@pytest.mark.parametrize(
    "text, want",
    [
        ((FIX / "preserve.md").read_bytes().decode("utf-8"),
         {12: -1, 14: 12, 16: 12, 17: 12, 29: -1, 30: 29}),
        ((FIX / "nested.md").read_bytes().decode("utf-8"),
         {2: -1, 3: 2, 4: 3, 5: 3, 6: 2, 7: 6}),
        ((FIX / "simple.md").read_bytes().decode("utf-8"), {2: -1, 3: 2, 4: 2}),
        (INSERTION_TEXTS[0], {1: -1, 2: 1, 4: 1}),
        (INSERTION_TEXTS[1], {1: -1, 5: 1}),
    ],
    ids=["preserve", "nested", "simple", "col0-note", "heading-between"],
)
def test_parse_parents_known_maps(text, want):
    """Hand-written {node line index: parent line index, -1 for the root}."""
    kinds, _bodies, _ = wbs_parser._classify_lines(text.splitlines(keepends=True))
    assert wbs_parser._parse_parents(kinds) == want


# #764 — one write path: prepare_write, write_markdown(check=), write_document


def test_write_document_writes_bytes_verbatim(variants):
    p = variants["crlf-nofinal"]
    text = p.read_bytes().decode("utf-8")
    p.write_bytes(b"old")
    wbs_parser.write_document(p, text)
    assert p.read_bytes() == text.encode("utf-8")
    assert not p.read_bytes().endswith(b"\n")


def test_write_document_exclusive(tmp_path):
    p = tmp_path / "new.md"
    wbs_parser.write_document(p, "x\n", exclusive=True)
    assert p.read_bytes() == b"x\n"
    with pytest.raises(FileExistsError):
        wbs_parser.write_document(p, "y\n", exclusive=True)
    assert p.read_bytes() == b"x\n"


def test_write_document_replace_is_atomic_under_kill(tmp_path, monkeypatch):
    # #749: temp + os.replace — a write killed at the replace leaves the old
    # bytes whole and the temp behind; the next write removes it and lands.
    p = tmp_path / "WBS.md"
    p.write_bytes(b"old\n")
    tmp = tmp_path / ".devagent-wbs-tmp.WBS.md"

    def killed(_src, _dst):
        raise KeyboardInterrupt

    with monkeypatch.context() as m:
        m.setattr(os, "replace", killed)
        with pytest.raises(KeyboardInterrupt):
            wbs_parser.write_document(p, "new\n")
    assert p.read_bytes() == b"old\n"
    assert tmp.exists()
    wbs_parser.write_document(p, "newer\n")
    assert p.read_bytes() == b"newer\n"
    assert not tmp.exists()


@pytest.mark.skipif(os.name != "posix", reason="POSIX symlink and mode semantics")
def test_write_document_keeps_symlink(tmp_path):
    real = tmp_path / "real" / "WBS.md"
    real.parent.mkdir()
    real.write_bytes(b"old\n")
    link = tmp_path / "WBS.md"
    link.symlink_to(real)
    wbs_parser.write_document(link, "new\n")
    assert link.is_symlink()
    assert real.read_bytes() == b"new\n"
    assert not (real.parent / ".devagent-wbs-tmp.WBS.md").exists()


@pytest.mark.skipif(os.name != "posix", reason="POSIX symlink and mode semantics")
def test_write_document_preserves_mode(tmp_path):
    p = tmp_path / "WBS.md"
    p.write_bytes(b"old\n")
    p.chmod(0o640)
    wbs_parser.write_document(p, "new\n")
    assert stat.S_IMODE(p.stat().st_mode) == 0o640
    old = os.umask(0o022)
    try:
        q = tmp_path / "fresh.md"
        wbs_parser.write_document(q, "x\n", exclusive=True)
    finally:
        os.umask(old)
    assert stat.S_IMODE(q.stat().st_mode) == 0o644      # umask mode, never a 0600 temp's


def test_parse_file_retries_a_windows_sharing_violation(tmp_path, monkeypatch):
    # #749 P2 (measured on Windows): an open landing inside write_document's
    # replace raises a transient PermissionError; parse_file retries it
    # through _toml.py's _retry_windows_share. Deterministic: the first two
    # opens fail, and both os.name reads are pinned to "nt".
    import types
    p = tmp_path / "WBS.md"
    p.write_bytes(b"# W\n\n- [ ] A\n")
    calls = []
    real_open = open

    def flaky(*a, **k):
        calls.append(1)
        if len(calls) <= 2:
            raise PermissionError(13, "sharing violation")
        return real_open(*a, **k)

    wbs_parser._retry_windows_share(lambda: None)          # load _toml.py once
    monkeypatch.setattr(wbs_parser, "open", flaky, raising=False)
    monkeypatch.setattr(wbs_parser, "os", types.SimpleNamespace(name="nt"))
    monkeypatch.setattr(wbs_parser._TOML_LIB, "os", types.SimpleNamespace(name="nt"))
    tree = wbs_parser.parse_file(p)
    assert len(calls) == 3
    assert tree["children"][0]["text"] == "A"


def test_prepare_write_returns_the_text_and_writes_nothing(tmp_path):
    p = _w(tmp_path)
    tree = wbs_parser.parse_file(p)
    tree["children"][1]["glyph"] = "x"
    want = W_MD.replace("- [ ] B {", "- [x] B {")
    assert wbs_parser.prepare_write(p, tree) == want
    assert p.read_bytes() == W_MD.encode("utf-8")
    tree["children"] = tree["children"][:1]
    with pytest.raises(wbs_parser._NodeRemoved,
                       match=re.escape(f"{p} line 7: node 'B' is not in the tree")):
        wbs_parser.prepare_write(p, tree)
    assert p.read_bytes() == W_MD.encode("utf-8")


def test_write_markdown_check_veto(tmp_path):
    p = _w(tmp_path)
    tree = wbs_parser.parse_file(p)
    tree["children"][1]["glyph"] = "x"
    want = W_MD.replace("- [ ] B {", "- [x] B {")
    seen = []

    def veto(old, new):
        seen.append((old, new))
        return False

    with pytest.raises(ValueError, match=re.escape(f"{p} check refused the write")):
        wbs_parser.write_markdown(p, tree, check=veto)
    assert seen == [(W_MD, want)]
    assert p.read_bytes() == W_MD.encode("utf-8")
    assert wbs_parser.write_markdown(p, tree, check=lambda old, new: True) is True
    assert p.read_bytes() == want.encode("utf-8")


@pytest.fixture
def doc_writes(monkeypatch):
    calls = []
    monkeypatch.setattr(
        wbs_parser, "write_document",
        lambda path, text, *, exclusive=False: calls.append((path, text, exclusive)),
    )
    return calls


def test_write_markdown_routes_through_write_document(tmp_path, doc_writes):
    p = _w(tmp_path)
    tree = wbs_parser.parse_file(p)
    assert wbs_parser.write_markdown(p, tree) is False
    assert doc_writes == []
    tree["children"][1]["glyph"] = "x"
    assert wbs_parser.write_markdown(p, tree) is True
    assert doc_writes == [(p, W_MD.replace("- [ ] B {", "- [x] B {"), False)]


def test_check_runs_on_a_noop_render(tmp_path, doc_writes):
    p = _w(tmp_path)
    tree = wbs_parser.parse_file(p)
    with pytest.raises(ValueError, match=re.escape(f"{p} check refused the write")):
        wbs_parser.write_markdown(p, tree, check=lambda old, new: False)
    assert doc_writes == []


# #764 — the `render` CLI refuses removals unless given --allow-removals

LEAF_B = "  - [~] Leaf B {issue: Issue-2, est: 1w, depends_on: Issue-1}\n"
RENDER_USAGE = "usage: wbs-parser.py {parse|edges|leaves|render [--allow-removals]} <path>"


def _cli_tree(tmp_path, variants, edit):
    p = variants["lf"]
    tree = wbs_parser.parse_file(p)
    edit(tree)
    j = tmp_path / "tree.json"
    j.write_bytes(json.dumps(tree).encode("utf-8"))
    return p, str(j)


def _render_cli(*args):
    """(rc, stdout bytes, stderr text); stderr's line ends are the host's."""
    res = subprocess.run([sys.executable, PARSER, "render", *args], capture_output=True)
    return res.returncode, res.stdout, res.stderr.decode("utf-8").replace("\r\n", "\n")


def _drop_leaf_b(tree):
    epic = tree["children"][0]
    epic["children"] = [n for n in epic["children"] if n["text"] != "Leaf B"]


def test_render_cli_refuses_a_removed_node(tmp_path, variants):
    _p, j = _cli_tree(tmp_path, variants, _drop_leaf_b)
    rc, out, err = _render_cli(j)
    assert rc == 1
    assert out == b""
    assert err == (
        "wbs-parser.py render: line 17: node 'Leaf B' is not in the tree; "
        "pass --allow-removals to drop removed nodes\n"
    )


def test_render_cli_allow_removals_drops_the_line(tmp_path, variants):
    p, j = _cli_tree(tmp_path, variants, _drop_leaf_b)
    rc, out, err = _render_cli("--allow-removals", j)
    assert (rc, err) == (0, "")
    assert out == p.read_bytes().replace(LEAF_B.encode("utf-8"), b"")


def test_render_cli_allow_removals_after_the_path(tmp_path, variants):
    p, j = _cli_tree(tmp_path, variants, _drop_leaf_b)
    rc, out, err = _render_cli(j, "--allow-removals")
    assert (rc, err) == (0, "")
    assert out == p.read_bytes().replace(LEAF_B.encode("utf-8"), b"")


def test_render_cli_unknown_flag_is_a_usage_error(tmp_path, variants):
    _p, j = _cli_tree(tmp_path, variants, _drop_leaf_b)
    rc, out, err = _render_cli("--allow-removal", j)
    assert rc == 2
    assert out == b""
    assert err.splitlines() == [
        "wbs-parser.py render: unknown flag '--allow-removal'",
        RENDER_USAGE,
    ]


def test_render_cli_move_refusal_has_no_hint(tmp_path, variants):
    _p, j = _cli_tree(tmp_path, variants, lambda t: t["children"][0]["children"].reverse())
    rc, out, err = _render_cli("--allow-removals", j)
    assert rc == 1
    assert out == b""
    assert err == (
        "wbs-parser.py render: line 15: node 'Leaf A' moved; "
        "moving or reordering nodes is not supported\n"
    )


# #780 — the parser reads one-line `<!-- wbs-<key>: <value> -->` directives
# Twin of test_wbs_import.py::test_exclusions_parse_one_line_union's text.
EXCL_TEXT = ("<!-- wbs-exclude: Issue-1, Issue-2 -->\n"          # 1
             "  <!-- wbs-exclude: Issue-5 Issue-6,Issue-7 -->\n"  # 2 indented, mixed separators
             "```\n<!-- wbs-exclude: Issue-9 -->\n```\n"          # 3-5 fenced: not read
             "<!-- wbs-exclude: #4, Issue-8 -->\n"                # 6 a bad token
             "<!-- wbs-exclude: Issue-3\n-->\n"                   # 7-8 two lines
             "<!-- wbs-exclude Issue-5 -->\n"                     # 9 no colon
             "<!-- WBS-Exclude: Issue-5 -->\n"                    # 10 wrong case
             "Prose names the wbs-exclude: Issue-11 convention.\n"  # 11 silent
             "<!-- wbs-exclude: 12 -->\n"                         # 12 a bare id
             "<!-- wbs-exclude: Issue-5. Issue-x Issue-99 -->\n")  # 13 bad shapes; 99 well formed
EXCL_IDS = [(1, "Issue-1"), (1, "Issue-2"), (2, "Issue-5"), (2, "Issue-6"), (2, "Issue-7"),
            (6, "Issue-8"), (12, "12"), (13, "Issue-5."), (13, "Issue-x"), (13, "Issue-99")]


def _excl_warnings():
    near = f"not an exclusion line ({wbs_parser.EXCLUDE_WANT}); ignored"
    return ["line 6: '#4' is not an issue id; ignored",
            f"line 7: {near}", f"line 9: {near}", f"line 10: {near}"]


def test_parse_text_exclusions_are_grammar_only():
    tree = wbs_parser.parse_text(EXCL_TEXT)
    assert tree["exclusions"] == EXCL_IDS
    assert tree["exclusion_warnings"] == _excl_warnings()
    # the fenced line 4 and the prose line 11 give nothing
    assert not [ln for ln, _i in tree["exclusions"] if ln in (4, 11)]
    assert not [w for w in tree["exclusion_warnings"]
                if w.startswith(("line 4:", "line 11:"))]


def test_parse_text_collects_but_never_prints_exclusion_warnings(capsys):
    wbs_parser.parse_text(EXCL_TEXT)
    assert capsys.readouterr().err == ""


def test_parse_text_without_directives_has_empty_exclusion_keys():
    for tree in (wbs_parser.parse_text(""), wbs_parser.parse_file(FIX / "simple.md")):
        assert tree["exclusions"] == []
        assert tree["exclusion_warnings"] == []


def test_directive_reader_reads_only_known_keys():
    assert wbs_parser.DIRECTIVE_KEYS == ("exclude", "scope")
    tree = wbs_parser.parse_text("<!-- wbs-scope: 1-9 -->\n<!-- wbs-foo: x -->\n")
    assert tree["exclusions"] == []
    assert tree["exclusion_warnings"] == []
    assert tree["scopes"] == [(1, "1-9")]
    kinds, bodies, _ = wbs_parser._classify_lines(["<!-- wbs-exclude: A -->"])
    # The value is RAW: the leading space is the contract #797's key extends;
    # callers strip.
    assert wbs_parser._directives(kinds, bodies) == [(1, "exclude", " A")]


def test_exclusion_grammar_constants_live_in_the_parser():
    assert wbs_parser.EXCLUDE_KEY == "wbs-exclude:"


# #797 — the wbs-scope line, read by the same directive reader
SCOPE_TEXT = (
    "<!-- wbs-scope: all -->\n"                                    # 1
    "  <!-- wbs-scope:  epic:Issue-2  -->\n"                       # 2
    "```\n"                                                        # 3
    "<!-- wbs-scope: open-only -->\n"                              # 4: fenced
    "```\n"                                                        # 5
    "<!-- WBS-Scope: all -->\n"                                    # 6: unparsed
    "<!-- wbs-scope: since:2026-03-01\n"                           # 7: unparsed
    "-->\n"                                                        # 8
    "the wbs-scope: x convention\n"                                # 9: prose
    "<!-- wbs-scope: -->\n"                                        # 10: empty value
    "<!-- the wbs-scope line below was written by wbs init -->\n"  # 11: a mention
    "<!-- wbs-scope all -->\n"                                     # 12: unparsed
)


def test_parse_text_reads_scope_lines_grammar_only():
    tree = wbs_parser.parse_text(SCOPE_TEXT)
    assert tree["scopes"] == [(1, "all"), (2, "epic:Issue-2"), (6, None), (7, None),
                              (10, ""), (12, None)]
    assert tree["exclusions"] == []
    assert tree["exclusion_warnings"] == []


def test_scope_key_constant_lives_in_the_parser():
    assert wbs_parser.SCOPE_KEY == "wbs-scope:"


def test_parse_text_without_directives_has_empty_scopes():
    for tree in (wbs_parser.parse_text(""), wbs_parser.parse_file(FIX / "simple.md")):
        assert tree["scopes"] == []


def test_parse_cli_json_carries_exclusions(tmp_path):
    p = tmp_path / "W.md"
    p.write_bytes(EXCL_TEXT.encode("utf-8"))
    res = subprocess.run([sys.executable, PARSER, "parse", str(p)], capture_output=True,
                         check=True)
    tree = json.loads(res.stdout.decode("utf-8"))
    assert tree["exclusions"] == [[ln, i] for ln, i in EXCL_IDS]
    assert tree["exclusion_warnings"] == _excl_warnings()
    assert all(isinstance(w, str) for w in tree["exclusion_warnings"])


# #780 — inserted_only lives next to render_document
def test_inserted_only_postcondition_fires():
    io = wbs_parser.inserted_only
    old = "a\nb\nc\n"
    assert io(old, old)
    assert io(old, "x\na\nb\ny\nc\nz\n")
    assert not io(old, "a\nB\nc\n")              # a mutated line
    assert not io(old, "a\nc\n")                 # a deleted line
    assert not io(old, "a\nx\nc\nb\n")           # an old line moved
    assert not io(old, "a\r\nb\nc\n")            # a changed terminator
    assert io("a\nb", "a\nb\nx")                 # an unterminated last line gains the EOL
    assert io("a\r\nb", "a\r\nb\r\nx")
    assert not io("a\nb", "a\nb\r\nx")           # ... the file's EOL only
    assert not io("a\nb", "a\nb\n")              # ... and only when a line follows it
    assert not io("a\nb", "a\nbz\nx")


def test_line_ends_is_the_one_eol_rule():
    le = wbs_parser._line_ends
    assert le(["a\r\n", "b"], ["a", "b"]) == (["\r\n", ""], "\r\n")
    assert "a\rb".splitlines(keepends=True) == ["a\r", "b"]
    assert le(["a\r", "b"], ["a", "b"]) == (["\r", ""], "\r")
    assert le([], []) == ([], "\n")


def _defs_named(source, name):
    return sum(1 for n in ast.walk(ast.parse(source))
               if isinstance(n, ast.FunctionDef) and n.name == name)


def test_inserted_only_has_one_home():
    # planted control: the walker sees a definition (the literal is split so
    # the AC's git grep for the definition finds only the real one)
    assert _defs_named("def " + "inserted_only(a, b):\n    pass\n", "inserted_only") == 1
    hits = {p.name: _defs_named(p.read_text(encoding="utf-8"), "inserted_only")
            for p in sorted((REPO / "scripts" / "lib").glob("*.py"))}
    assert {k: v for k, v in hits.items() if v} == {"wbs-parser.py": 1}


# --- #761: insert_exclusion, the renderer `wbs exclude` writes with ---------------
_XL = "<!-- wbs-exclude: Issue-12 -->"


def test_insert_exclusion_line_format():
    assert (wbs_parser.insert_exclusion("", ["Issue-12", "Issue-40"])
            == "<!-- wbs-exclude: Issue-12, Issue-40 -->\n")


ANCHOR_TEXT = (
    "# T\n"                                   # 1
    "<!-- wbs-exclude: Issue-1 -->\n"         # 2  well formed: A
    "- [ ] Node {issue: Issue-3}\n"           # 3
    "<!-- wbs-exclude: Issue-2 -->\n"         # 4  well formed: B, the anchor
    "<!-- WBS-Exclude: Issue-4 -->\n"         # 5  a near miss
    "<!-- wbs-exclude: Issue-5\n"             # 6  a comment split
    "-->\n"                                   # 7  over two lines
    "```\n"                                   # 8
    "<!-- wbs-exclude: Issue-6 -->\n"         # 9  fenced
    "```\n"                                   # 10
    "Tail prose.\n"                           # 11
)


def test_insert_exclusion_follows_the_last_well_formed_line():
    lines = ANCHOR_TEXT.splitlines(keepends=True)
    want = "".join(lines[:4]) + _XL + "\n" + "".join(lines[4:])
    assert wbs_parser.insert_exclusion(ANCHOR_TEXT, ["Issue-12"]) == want


BAD_TOKEN_TEXT = "<!-- wbs-exclude: Issue-1 -->\n<!-- wbs-exclude: Issue-x--> -->\nprose\n"


def test_insert_exclusion_anchors_on_a_line_with_bad_tokens():
    assert wbs_parser.insert_exclusion(BAD_TOKEN_TEXT, ["Issue-12"]) == (
        "<!-- wbs-exclude: Issue-1 -->\n<!-- wbs-exclude: Issue-x--> -->\n"
        + _XL + "\nprose\n")


SCOPE_ONLY_TEXT = "<!-- wbs-scope: all -->\nprose\n"


def test_insert_exclusion_ignores_scope_lines():
    assert (wbs_parser.insert_exclusion(SCOPE_ONLY_TEXT, ["Issue-12"])
            == SCOPE_ONLY_TEXT + _XL + "\n")


INDENTS = ["  ", "\t", " \t "]


def _indented(indent):
    return f"- [ ] Epic {{issue: Issue-1}}\n{indent}<!-- wbs-exclude: Issue-40 -->\nend\n"


@pytest.mark.parametrize("indent", INDENTS)
def test_insert_exclusion_copies_the_anchor_indent(indent):
    new = wbs_parser.insert_exclusion(_indented(indent), ["Issue-12"])
    assert new.splitlines()[2] == indent + _XL
    assert new == _indented(indent).replace("end\n", indent + _XL + "\nend\n")


EOLS = ["\r\n", "\r"]


@pytest.mark.parametrize("eol", EOLS)
def test_insert_exclusion_uses_the_file_eol(eol):
    old = eol.join(["# T", "<!-- wbs-exclude: Issue-40 -->", "end", ""])
    want = eol.join(["# T", "<!-- wbs-exclude: Issue-40 -->", _XL, "end", ""])
    assert wbs_parser.insert_exclusion(old, ["Issue-12"]) == want
    # no anchor: appended, with the same terminator
    old = eol.join(["# T", "end", ""])
    assert wbs_parser.insert_exclusion(old, ["Issue-12"]) == old + _XL + eol


APPEND_CASES = [
    ("a\nb\n", "a\nb\n" + _XL + "\n"),
    ("a\nb", "a\nb\n" + _XL),
    ("a\r\nb", "a\r\nb\r\n" + _XL),
    ("", _XL + "\n"),
    ("x\n<!-- wbs-exclude: A -->", "x\n<!-- wbs-exclude: A -->\n" + _XL),
]


@pytest.mark.parametrize("old, want", APPEND_CASES)
def test_insert_exclusion_appends_by_701(old, want):
    assert wbs_parser.insert_exclusion(old, ["Issue-12"]) == want


def _unnumbered(warnings):
    return Counter(re.sub(r"^line [0-9]+: ", "", w) for w in warnings)


TAKES_EFFECT_INPUTS = (
    [ANCHOR_TEXT, BAD_TOKEN_TEXT, SCOPE_ONLY_TEXT]
    + [_indented(i) for i in INDENTS]
    + [e.join(["# T", "<!-- wbs-exclude: Issue-40 -->", "end", ""]) for e in EOLS]
    + [e.join(["# T", "end", ""]) for e in EOLS]
    + [old for old, _want in APPEND_CASES]
)


@pytest.mark.parametrize("ids", [["Issue-12"], ["Issue-12", "Issue-40"]])
@pytest.mark.parametrize("old", TAKES_EFFECT_INPUTS)
def test_insert_exclusion_output_is_inserted_only_and_takes_effect(old, ids):
    new = wbs_parser.insert_exclusion(old, ids)
    assert wbs_parser.inserted_only(old, new)
    before, after = wbs_parser.parse_text(old), wbs_parser.parse_text(new)
    assert (Counter(i for _ln, i in after["exclusions"])
            == Counter(i for _ln, i in before["exclusions"]) + Counter(ids))
    assert (_unnumbered(after["exclusion_warnings"])
            == _unnumbered(before["exclusion_warnings"]))


@pytest.mark.parametrize("ids", [[], ["a b"], ["x-->"]])
def test_insert_exclusion_refuses_empty_or_bad_ids(ids):
    with pytest.raises(ValueError):
        wbs_parser.insert_exclusion("a\n", ids)


# --- the estimate contract (#737) ------------------------------------------------

def _r(key, raw, cls, low=None, high=None, quantity=None, unit=None):
    want = {"key": key, "raw": raw, "class": cls, "low": low, "high": high,
            "quantity": quantity, "unit": unit}
    return pytest.param(key, raw, want, id=f"{key}-{raw!r}")


FREE_TEXT = "1d (actual ~14h wall-clock + 2h hands-on)"

ESTIMATE_ROWS = [
    _r("est", None, "absent"),
    _r("est", "?w", "placeholder"),
    _r("est", "?", "placeholder"),
    _r("est", "?pr", "placeholder"),
    _r("est", "1w", "time", 40, 40),
    _r("est", "3d", "time", 24, 24),
    _r("est", "1.5d", "time", 12, 12),
    _r("est", "6h", "time", 6, 6),
    _r("est", "0w", "time", 0, 0),
    _r("est", "2-4d", "time", 16, 32),
    _r("est", "0.5-1.5h", "time", 0.5, 1.5),
    _r("est", "2-2d", "time", 16, 16),
    _r("est", "20pr", "non-time", quantity=20, unit="pr"),
    _r("est", "2.5pr", "non-time", quantity=2.5, unit="pr"),
    _r("est", "1W", "non-time", quantity=1, unit="W"),       # exact units
    _r("est", "500k", "non-time", quantity=500, unit="k"),
    _r("est", "4-2d", "unparseable"),                         # low <= high
    _r("est", "2-4pr", "unparseable"),                        # no non-time range
    _r("est", "2d-4d", "unparseable"),                        # one trailing unit
    _r("est", "2..4d", "unparseable"),
    _r("est", "2 - 4d", "unparseable"),
    _r("est", " 1w", "unparseable"),                          # no strip
    _r("est", "?3d", "unparseable"),
    _r("est", "?-4d", "unparseable"),
    _r("est", "5", "unparseable"),                            # suffix only
    _r("est", "", "unparseable"),                             # absent only for None
    _r("est", "9999999999h", "unparseable"),                  # digit caps
    _r("est", ["1w", "2w"], "unparseable"),
    _r("est", 5, "unparseable"),
    _r("est", FREE_TEXT, "unparseable"),
    _r("tok", None, "absent"),
    _r("tok", "?", "placeholder"),
    _r("tok", "?M", "placeholder"),
    _r("tok", "?w", "placeholder"),
    _r("tok", "500k", "tokens", 500000, 500000),
    _r("tok", "2M", "tokens", 2000000, 2000000),
    _r("tok", "1.5M", "tokens", 1500000, 1500000),
    _r("tok", "1.5k", "tokens", 1500, 1500),
    _r("tok", "0k", "tokens", 0, 0),
    _r("tok", "1-3M", "tokens", 1000000, 3000000),
    _r("tok", "250-750k", "tokens", 250000, 750000),
    _r("tok", "3-1M", "unparseable"),                         # low <= high
    _r("tok", "500000", "unparseable"),                       # suffix only
    _r("tok", "500K", "unparseable"),                         # exact units
    _r("tok", "2m", "unparseable"),
    _r("tok", "2d", "unparseable"),
    _r("tok", "48pr", "unparseable"),
    _r("tok", "500k-2M", "unparseable"),
    _r("tok", "0.0005k", "unparseable"),                      # whole tokens
    _r("tok", "0.5-1.0005k", "unparseable"),
    _r("tok", "0.0005-1k", "unparseable"),                    # whole low bound too
    _r("tok", ["1M", "2M"], "unparseable"),
]


@pytest.mark.parametrize("key,raw,want", ESTIMATE_ROWS)
def test_classify_estimate_rows(key, raw, want):
    got = wbs_parser.classify_estimate(key, raw)
    assert got == want
    assert got["raw"] is raw
    for field in ("low", "high", "quantity"):
        v = got[field]
        assert v is None or type(v) in (int, float), (field, v)   # never a Decimal
        if v is not None and float(v).is_integer():
            assert type(v) is int, (field, v)


def test_estimate_tables_pinned():
    # AC3: the conversions, and the class vocabularies, as literals.
    assert wbs_parser.HOUR_FACTORS == {"h": 1, "d": 8, "w": 40}
    assert wbs_parser.TOKEN_FACTORS == {"k": 1000, "M": 1000000}
    assert wbs_parser.ESTIMATE_KEYS == ("est", "tok")
    assert wbs_parser.EST_CLASSES == ("absent", "placeholder", "time", "non-time", "unparseable")
    assert wbs_parser.TOK_CLASSES == ("absent", "placeholder", "tokens", "unparseable")
    got = [wbs_parser.classify_estimate("est", v) for v in ("1h", "1d", "1w")]
    assert [(c["low"], c["high"]) for c in got] == [(1, 1), (8, 8), (40, 40)]


def test_classify_estimate_ignores_the_ambient_decimal_context():
    # #737 red-team: bounds do not depend on the caller's decimal context.
    with decimal.localcontext() as ctx:
        ctx.prec = 3
        ctx.traps[decimal.Inexact] = True
        tok = wbs_parser.classify_estimate("tok", "123456.789M")
        est = wbs_parser.classify_estimate("est", "123456.5h")
    assert (tok["class"], tok["low"], tok["high"]) == ("tokens", 123456789000, 123456789000)
    assert (est["class"], est["low"], est["high"]) == ("time", 123456.5, 123456.5)


@pytest.mark.parametrize("key", ["cost", "EST", ""])
def test_classify_estimate_refuses_other_keys(key):
    with pytest.raises(ValueError) as err:
        wbs_parser.classify_estimate(key, "1w")
    assert str(err.value) == wbs_parser.ESTIMATE_KEY_ERROR.format(key)


def _by_marker(nodes, marker):
    hits = [n for n in nodes if marker in n["text"].split()]
    assert len(hits) == 1, (marker, hits)
    return hits[0]


EST_FORMS = {  # marker -> (est class, low, high, quantity, unit)
    "f-parent-time": ("time", 320, 320, None, None),
    "f-week": ("time", 40, 40, None, None),
    "f-days": ("time", 24, 24, None, None),
    "f-decimal-days": ("time", 12, 12, None, None),
    "f-parent-pr": ("non-time", None, None, 48, "pr"),
    "f-placeholder": ("placeholder", None, None, None, None),
    "f-pr": ("non-time", None, None, 20, "pr"),
    "f-decimal-pr": ("non-time", None, None, 2.5, "pr"),
    "f-free-text": ("unparseable", None, None, None, None),
    "f-bad-placeholder": ("unparseable", None, None, None, None),
    "f-range": ("time", 16, 32, None, None),
    "f-tok-point": ("placeholder", None, None, None, None),
    "f-absent": ("absent", None, None, None, None),
}
TOK_FORMS = {"f-range": (1000000, 3000000), "f-tok-point": (500000, 500000)}


def test_est_forms_fixture():
    # AC2: every measured form through parse_file, then the helper.
    tree = wbs_parser.parse_file(FIX / "est-forms.md")
    nodes = list(_walk(tree))
    assert len(nodes) == 13
    leaf_ids = {id(n) for n in wbs_parser.leaves(tree)}
    assert len(leaf_ids) == 11
    assert set(EST_FORMS) == {m for n in nodes for m in n["text"].split() if m.startswith("f-")}
    for marker, (cls, low, high, quantity, unit) in EST_FORMS.items():
        node = _by_marker(nodes, marker)
        got = wbs_parser.classify_estimate("est", node["meta"].get("est"))
        assert (got["class"], got["low"], got["high"], got["quantity"], got["unit"]) == \
            (cls, low, high, quantity, unit), marker
        tok = wbs_parser.classify_estimate("tok", node["meta"].get("tok"))
        if marker in TOK_FORMS:
            assert (tok["class"], tok["low"], tok["high"]) == ("tokens", *TOK_FORMS[marker])
        else:
            assert tok["class"] == "absent", marker
    assert _by_marker(nodes, "f-free-text")["meta"]["est"] == FREE_TEXT
    # a leaf reader never meets a parent's est
    for marker in ("f-parent-time", "f-parent-pr"):
        parent = _by_marker(nodes, marker)
        assert parent["children"]
        assert id(parent) not in leaf_ids


def test_estimate_value_needs_no_wbs_context():
    # AC2's plan-line row: a value read from a plan line, not a WBS node.
    text = (FIX / "est-forms-plan.md").read_text(encoding="utf-8")
    lines = re.findall(r"^- (est|tok): (.+)$", text, re.M)
    assert lines == [("est", "3-5h"), ("tok", "400-600k")]
    est, tok = (wbs_parser.classify_estimate(k, v) for k, v in lines)
    assert (est["class"], est["low"], est["high"]) == ("time", 3, 5)
    assert (tok["class"], tok["low"], tok["high"]) == ("tokens", 400000, 600000)


HOSTILE = ["9" * 200000 + "h", "?" + "a" * 200000 + "1",
           "1-" * 100000 + "d", "1." + "0" * 200000 + "k"]


@pytest.mark.parametrize("key", ["est", "tok"])
def test_classify_estimate_hostile_values(key):
    for value in HOSTILE:
        start = time.monotonic()
        got = wbs_parser.classify_estimate(key, value)
        assert time.monotonic() - start < 2, value[:12]
        assert got["class"] == "unparseable", value[:12]


ESTIMATE_API = ("classify_estimate", "ESTIMATE_KEYS", "HOUR_FACTORS", "TOKEN_FACTORS",
                "EST_CLASSES", "TOK_CLASSES", "est_num", "ESTIMATE_PLACEHOLDER_RE",
                "ESTIMATE_VALUE_RE", "ESTIMATE_KEY_ERROR")


def test_module_docstring_names_estimate_api():
    doc = wbs_parser.__doc__
    assert [n for n in ESTIMATE_API if f"`{n}`" not in doc] == []


def test_tok_is_a_known_key():
    # #737: `tok` joins KNOWN_META_KEYS; a range stays one string in meta.
    node = wbs_parser.parse_text("- [ ] a {est: 2-4d, tok: 1-3M, zz: 1}\n")["children"][0]
    assert node["meta"] == {"est": "2-4d", "tok": "1-3M", "zz": "1"}
    assert node["meta_unknown_keys"] == ["zz"]
    assert node["parse_warnings"] == []
    nodes = list(_walk(wbs_parser.parse_file(FIX / "est-forms.md")))
    assert len(nodes) == 13
    assert [n["meta_unknown_keys"] for n in nodes] == [[]] * 13


CONTRACT_PROSE = ("agent time", "agent hours", "cost-report", "input-token equivalents",
                  "one trailing unit", "single value", "roll-up", "never summed",
                  "not an actual")
NODE_LINE = re.compile(r"^\s*- \[")


def _contract_text(text):
    """The prose of a contract home: node lines dropped (an example row must
    not supply a claim), `> ` markers removed, whitespace collapsed."""
    kept = [re.sub(r"^\s*>\s?", "", ln) for ln in text.splitlines()
            if not NODE_LINE.match(ln)]
    return " ".join(" ".join(kept).split())


def _factor_re(unit, factor):
    # bounded: `w = 40` inside `low = 40`, `h = 1` inside `high = 16` and
    # `k = 1000` inside `k = 1000000` do not count
    return re.compile(rf"(?<![\w`])`?{re.escape(unit)}`? = {factor}(?![\d])")


FACTORS = {**wbs_parser.HOUR_FACTORS, **wbs_parser.TOKEN_FACTORS}
CLASS_NAMES = tuple(dict.fromkeys(wbs_parser.EST_CLASSES + wbs_parser.TOK_CLASSES))


def _missing_contract_claims(text):
    flat = _contract_text(text)
    missing = [c for c in CONTRACT_PROSE if c not in flat]
    missing += [f"{u} = {f}" for u, f in FACTORS.items() if not _factor_re(u, f).search(flat)]
    missing += [f"`{c}`" for c in CLASS_NAMES if f"`{c}`" not in flat]
    return missing


def _template_without_estimate_note(text):
    """The template with its estimate note lines removed: the lines between
    the `> thinking, checking:` line and `> Unrecognized keys`."""
    lines = text.splitlines(keepends=True)
    start = next(i for i, ln in enumerate(lines) if ln.startswith("> thinking, checking:"))
    end = next(i for i, ln in enumerate(lines) if ln.startswith("> Unrecognized keys"))
    assert end - start > 1, "no estimate note lines between the anchors"
    return "".join(lines[:start + 1] + lines[end:])


def test_contract_homes_state_the_estimate_contract():
    # AC1 (#737): both homes state every claim; the test pins tokens built
    # from the constants, not sentences.
    template = TEMPLATE.read_text(encoding="utf-8")
    spec = _spec_131(SPEC.read_text(encoding="utf-8"))
    assert _missing_contract_claims(template) == []
    assert _missing_contract_claims(spec) == []
    # planted controls, one per claim kind, on each home's flattened prose
    for home in (template, spec):
        flat = _contract_text(home)
        assert _missing_contract_claims(flat.replace("one trailing unit", "")) == \
            ["one trailing unit"]
        for u, f in FACTORS.items():
            bumped = _factor_re(u, f).sub(lambda m, f=f: m.group(0)[:-len(str(f))] + str(f + 1), flat)
            assert _missing_contract_claims(bumped) == [f"{u} = {f}"], u
        assert _missing_contract_claims(flat.replace("`non-time`", "non-time")) == ["`non-time`"]
    # the example rows (a range in each key) cannot supply the range claims
    bare = _missing_contract_claims(_template_without_estimate_note(template))
    assert {"one trailing unit", "single value"} <= set(bare)
    assert re.search(r"est: 2-4d, tok: 1-3M", _template_without_estimate_note(template))


def test_template_example_rows_are_not_zero_estimates():
    nodes = list(_walk(wbs_parser.parse_text(TEMPLATE.read_text(encoding="utf-8"))))
    assert len(nodes) >= 3
    est = [wbs_parser.classify_estimate("est", n["meta"].get("est")) for n in nodes]
    assert not [e for e in est if e["class"] == "time" and e["high"] == 0]
    assert {"placeholder", "time"} <= {e["class"] for e in est}
    tok = [wbs_parser.classify_estimate("tok", n["meta"].get("tok"))["class"] for n in nodes]
    assert tok.count("tokens") == 1


ESTIMATE_RULE_NAMES = ("HOUR_FACTORS", "TOKEN_FACTORS", "ESTIMATE_VALUE_RE",
                       "ESTIMATE_PLACEHOLDER_RE")


def test_estimate_rule_has_one_home():
    # #737: the estimate tables and classify_estimate live in wbs-parser.py
    # alone; portfolio.py's interim classifier is gone. Planted controls first.
    assert _assigns_named("HOUR" + "_FACTORS: dict = {}\n", "HOUR_FACTORS") == 1
    assert _defs_named("def classify" + "_estimate(k, v):\n    pass\n", "classify_estimate") == 1
    hits = {}
    for p in sorted((REPO / "scripts" / "lib").glob("*.py")):
        src = p.read_text(encoding="utf-8")
        counts = {n: _assigns_named(src, n) for n in ESTIMATE_RULE_NAMES}
        counts["classify_estimate"] = _defs_named(src, "classify_estimate")
        if any(counts.values()):
            hits[p.name] = counts
    assert hits == {"wbs-parser.py": {**{n: 1 for n in ESTIMATE_RULE_NAMES},
                                      "classify_estimate": 1}}


# --- #754: the estimate provenance keys -----------------------------------------

def test_provenance_keys_are_known_meta_keys(tmp_path):
    src = "# t\n\n- [ ] A {issue: Issue-1, est: 1w, est_src: confirmed, tok: 1M, tok_src: derived}\n"
    leaf = wbs_parser.parse_text(src)["children"][0]
    assert leaf["meta_unknown_keys"] == []
    p = tmp_path / "WBS.md"
    p.write_bytes(src.encode("utf-8"))
    res = subprocess.run([sys.executable, PARSER, "parse", str(p)], capture_output=True,
                         text=True, check=True)
    assert json.loads(res.stdout)["children"][0]["meta_unknown_keys"] == []


@pytest.mark.parametrize("key", ["est", "tok"])
@pytest.mark.parametrize("src,want", [
    (None, (None, False)),
    ("confirmed", ("confirmed", False)),
    ("derived", ("derived", False)),
    ("guessed", (None, True)),
    ("", (None, True)),
    (["derived"], (None, True)),
])
def test_estimate_provenance(key, src, want):
    pkey = wbs_parser.PROVENANCE_KEYS[key]
    meta = {} if src is None else {pkey: src}
    assert wbs_parser.estimate_provenance(meta, key) == want


def test_estimate_provenance_mixed_leaf_and_bad_key():
    assert wbs_parser.PROVENANCE_KEYS == {"est": "est_src", "tok": "tok_src"}
    assert wbs_parser.PROVENANCE_VALUES == ("confirmed", "derived")
    meta = {"est": "1w", "tok": "1M", "tok_src": "confirmed"}
    assert wbs_parser.estimate_provenance(meta, "est") == (None, False)
    assert wbs_parser.estimate_provenance(meta, "tok") == ("confirmed", False)
    with pytest.raises(ValueError, match="key 'cost' is not est or tok"):
        wbs_parser.estimate_provenance(meta, "cost")


@pytest.mark.parametrize("pkey", ["est_src", "tok_src"])
def test_swallowed_provenance_key_is_diagnosed(pkey):
    text = f"- [ ] A {{issue: Issue-1, owner: @me {pkey}:confirmed}}\n"
    problems = wbs_parser.diagnose_text(text)["meta_problems"]
    assert problems == [(1, wbs_parser.META_UNREADABLE,
                         wbs_parser.SWALLOWED_NOSPACE.format("owner", pkey))]


# --- #754: the metadata-local edit of est, est_src, tok, tok_src ---------------

FOUR = [("est", "4-6h"), ("est_src", "confirmed"), ("tok", "1-3M"), ("tok_src", "confirmed")]


def test_estimate_splice_keeps_bytes(variants, tmp_path):
    for kind, p in variants.items():
        for text in META_NODES:
            tree = wbs_parser.parse_file(p)
            node = _find(tree, text)
            node["meta"].update(dict(FOUR))
            exp = tmp_path / "expected.md"
            assert wbs_bytes.set_keys(str(p), str(exp), text, FOUR) == 0
            assert wbs_parser.render_markdown(tree).encode("utf-8") == exp.read_bytes(), (kind, text)


def test_estimate_splice_replaces_glued_and_quoted_values():
    body = "- [ ] A {issue: Issue-1,est:1w ,  owner: @me}"
    meta = {"issue": "Issue-1", "est": "4-6h", "owner": "@me", "est_src": "confirmed"}
    assert wbs_parser.splice_node_line(body, meta) == (
        "- [ ] A {issue: Issue-1,est:4-6h ,  owner: @me, est_src: confirmed}")
    body = '- [ ] B {issue: Issue-2, est: "?w", note: "a, b"}'
    meta = {"issue": "Issue-2", "est": "2-3h", "note": "a, b"}
    assert wbs_parser.splice_node_line(body, meta) == '- [ ] B {issue: Issue-2, est: 2-3h, note: "a, b"}'


@pytest.mark.parametrize("body,want", [
    ("- [ ] A {est_src: confirmed, est: 1w}", "- [ ] A {est: 1w}"),
    ("- [ ] A {est: 1w, est_src: confirmed, owner: @me}", "- [ ] A {est: 1w, owner: @me}"),
    ("- [ ] A {est: 1w,est_src:confirmed}", "- [ ] A {est: 1w}"),
    ("- [ ] A {est_src: confirmed}", "- [ ] A {}"),
])
def test_provenance_key_removed_in_place(body, want):
    meta = wbs_parser.parse_text(body + "\n")["children"][0]["meta"]
    meta.pop("est_src")
    assert wbs_parser.splice_node_line(body, meta) == want


@pytest.mark.parametrize("eol", ["\n", "\r\n"])
@pytest.mark.parametrize("trail", ["", "   "])
def test_splice_adds_a_block_to_a_bare_leaf(eol, trail):
    src = f"# t{eol}{eol}- [ ] Write docs{trail}{eol}"
    tree = wbs_parser.parse_text(src)
    tree["children"][0]["meta"].update({"est": "4-6h", "est_src": "derived"})
    out = wbs_parser.render_markdown(tree)
    assert out == f"# t{eol}{eol}- [ ] Write docs {{est: 4-6h, est_src: derived}}{trail}{eol}"


def test_splice_refuses_what_it_cannot_express():
    assert wbs_parser.splice_node_line("- [ ] A {est: 1w, est: 2w}", {"est": "4h"}) is None
    body = '- [ ] A {note: "x, est: 3", est: 1w}'
    assert wbs_parser.splice_node_line(body, {"note": "x, est: 3", "est": "4h"}) is None
    # and the render regenerates such a line rather than mis-editing it
    tree = wbs_parser.parse_text(body + "\n")
    tree["children"][0]["meta"]["est"] = "4h"
    assert wbs_parser.render_markdown(tree) == '- [ ] A {note: "x, est: 3", est: 4h}\n'


def test_estimate_and_status_src_change_in_one_render():
    src = "# t\n\n- [ ] A {issue: Issue-1, est: 1-2h, est_src: confirmed,status_src:checklist}\n"
    tree = wbs_parser.parse_text(src)
    node = tree["children"][0]
    node["glyph"], node["state"] = "x", "done"
    node["meta"]["status_src"] = "tracker"
    node["meta"].pop("est_src")
    assert wbs_parser.render_markdown(tree) == (
        "# t\n\n- [x] A {issue: Issue-1, est: 1-2h,status_src:tracker}\n")


def test_status_src_splice_ignores_an_unchanged_list_estimate():
    # Preservation (green at HEAD): an unchanged list-valued est is never
    # touched. Mutant: splice every SPLICED_META_KEYS key present.
    src = "# t\n\n- [ ] A {issue: Issue-1, est: [1w, 2w],status_src: checklist}\n"
    tree = wbs_parser.parse_text(src)
    tree["children"][0]["meta"]["status_src"] = "tracker"
    assert wbs_parser.render_markdown(tree) == src.replace("checklist", "tracker")
