"""Tests for the portfolio JSON schema (#725): scripts/lib/portfolio-schema.json
and its stdlib checker scripts/lib/portfolio-check.py."""
import ast
import copy
import hashlib
import importlib.util
import json
import re
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
LIB = REPO / "scripts" / "lib"
CHECKER = LIB / "portfolio-check.py"
DOC = REPO / "docs" / "portfolio-schema.md"
SPEC = REPO / "docs" / "specs" / "2026-05-19-devagent-plugin-design.md"
HISTORY = REPO / "tests" / "fixtures" / "portfolio" / "schema-history"
EXAMPLE = REPO / "tests" / "fixtures" / "portfolio" / "example-1.0.json"
# The reader's own version: the live schema's. A "1.0" elsewhere names a
# document or a snapshot, not the reader.
READER = "1.8"


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    # Registered before exec: a frozen dataclass under `from __future__ import
    # annotations` looks its module up in sys.modules while it is being built.
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


pc = _load("portfolio_check", CHECKER)
wbs_parser = _load("wbs_parser", LIB / "wbs-parser.py")


def _schema():
    return copy.deepcopy(pc.load_schema())


def _write_schema(tmp_path, schema):
    path = tmp_path / "schema.json"
    path.write_text(json.dumps(schema), encoding="utf-8")
    return path



def test_schema_loads_and_is_reader_version():
    schema = pc.load_schema()
    assert "schema_version" in schema["properties"]
    assert schema["version"] == READER
    assert pc.parse_version(schema["version"]) == (1, 8)


def test_ready_via_parent_row_is_optional_boolean_or_null():
    node = pc.load_schema()["$defs"]["Node"]
    assert node["properties"]["ready_via_parent_row"]["type"] == ["boolean", "null"]
    assert "ready_via_parent_row" not in node["required"]


def test_schema_refuses_unsupported_keyword(tmp_path):
    schema = _schema()
    schema["$defs"]["Project"]["properties"]["project"]["pattern"] = "^a"
    with pytest.raises(pc.SchemaError) as e:
        pc.load_schema(_write_schema(tmp_path, schema))
    assert "pattern" in str(e.value)
    assert "Project/properties/project" in str(e.value)


def test_schema_refuses_nonlocal_and_cyclic_ref(tmp_path):
    schema = _schema()
    schema["properties"]["parse_report"]["items"] = {"$ref": "http://x"}
    with pytest.raises(pc.SchemaError, match="http://x"):
        pc.load_schema(_write_schema(tmp_path, schema))
    schema = _schema()
    schema["$defs"]["Loop"] = {"$ref": "#/$defs/Loop"}
    schema["properties"]["forecast"] = {"$ref": "#/$defs/Loop"}
    with pytest.raises(pc.SchemaError, match="cycl"):
        pc.load_schema(_write_schema(tmp_path, schema))


def test_schema_refuses_object_without_additional_properties(tmp_path):
    schema = _schema()
    schema["$defs"]["Node"]["properties"]["extra"] = {
        "type": "object", "properties": {"a": {"type": "string"}}}
    with pytest.raises(pc.SchemaError, match="Node/properties/extra.*additionalProperties"):
        pc.load_schema(_write_schema(tmp_path, schema))


def test_schema_refuses_version_key_off_root(tmp_path):
    schema = _schema()
    schema["$defs"]["Dep"]["version"] = "1.0"
    with pytest.raises(pc.SchemaError, match="version"):
        pc.load_schema(_write_schema(tmp_path, schema))


NODE = "projects[].nodes[]"
INVENTORY_PINS = [
    # (path, types, required, enum, minimum, maximum)
    ("schema", {"string"}, True, ("devagent-portfolio",), None, None),
    ("schema_version", {"string"}, True, None, None, None),
    ("projects[].status", {"string"}, True,
     ("read", "no_wbs", "no_devdoc_dir", "unreadable"), None, None),
    ("projects[].rollup", {"object", "null"}, True, None, None, None),
    (f"{NODE}.depth", {"integer"}, True, None, 1, None),
    (f"{NODE}.est.class", {"string"}, True,
     ("absent", "placeholder", "time", "non-time", "unparseable"), None, None),
    (f"{NODE}.est.src", {"string", "null"}, True,
     ("confirmed", "derived", None), None, None),
    (f"{NODE}.est.low_hours", {"number", "null"}, True, None, None, None),
    (f"{NODE}.h", {"integer", "null"}, True, None, 0, 4),
    (f"{NODE}.satisfies[]", {"string"}, False, None, None, None),
    (f"{NODE}.depends_on[].scope", {"string"}, True, ("local", "foreign"), None, None),
    ("projects[].issues[].stuck.reason", {"string", "null"}, True, None, None, None),
    ("projects[].issues[].next_step_number", {"integer", "null"}, True, None, None, None),
    ("projects[].rollup.remaining.non_time{}", {"number"}, False, None, None, None),
    ("parse_report[].source_line", {"integer", "null"}, True, None, 1, None),
]


@pytest.mark.parametrize("path,types,required,enum,minimum,maximum", INVENTORY_PINS,
                         ids=[p[0] for p in INVENTORY_PINS])
def test_inventory_pins_literal_paths(path, types, required, enum, minimum, maximum):
    spec = pc.inventory(pc.load_schema())[path]
    assert spec.types == frozenset(types)
    assert spec.required is required
    assert spec.enum == enum
    assert spec.minimum == minimum
    assert spec.maximum == maximum
    assert spec.reserved is None


def test_inventory_pins_reserved_slots():
    inv = pc.inventory(pc.load_schema())
    slots = {p: s.reserved for p, s in inv.items() if s.reserved}
    assert slots == {
        "forecast": "#742",
        "projects[].lanes": "#748",
        "projects[].forecast": "#742",
        "projects[].issues[].estimates": "#736",
    }
    lanes = inv["projects[].lanes"]
    assert lanes.types == frozenset({"object", "null"})
    assert lanes.required is False
    assert lanes.additional is True
    assert inv[f"{NODE}.meta"].additional == "schema"
    assert inv[NODE].additional is False


# Hand count of the field tables in docs/portfolio-schema.md: document 6,
# project 9 + `projects[]`, node 17 + `nodes[]` + `meta{}` + `meta{}[]`
# + `meta_unknown_keys[]` + `satisfies[]` + `depends_on[]`, est 7 + `raw[]`,
# dep 5, issue entry 8 + `issues[]` + `nodes[]`, stuck 3, rollup 2
# (`by_state`, `remaining`) + 7 states x (1 + 4 counts) + remaining 7
# + `non_time{}`, report entry 4 + `parse_report[]`, models 7 (`models`,
# 2 classes x (the class + `value` + `source`); #890). #735, schema 1.3: the
# defined issue slot's children 29 (milestones 5, sessions 5, time 7, tokens
# 12), the project field 22 (itself, overhead, rules 3, sessions 5, tokens 12)
# and the top-level object 23 (itself, actuals_version, generated_at,
# unassigned + `unassigned[]`, cwd, sessions 5, tokens 12). #963, schema 1.4:
# issue entry 9 (`parked`), stuck 4 (`kind`).
INVENTORY_SIZE = (6 + 10 + 23 + 8 + 5 + 11 + 4 + 2 + 35 + 8 + 5 + 7 + 29 + 22 + 23
                  # #1281, schema 1.5: time.kinds, kinds{}, kinds{}.main, kinds{}.subagents,
                  # tokens.by_model, by_model{} (issue slots only). Its own term, so a sibling
                  # branch's +N merges beside it rather than into the same literal.
                  + 6
                  # #1271, schema 1.6: parse_report[].cause
                  + 1
                  # #1272, schema 1.7: actuals.sources, sources[], its source/project/status,
                  # actuals.hosts, hosts[]
                  + 7
                  # #1343, schema 1.8: time.spans, its busy and waiting, each one's items and
                  # their host/start/end (11), milestones[].step and .revision (issue slots only)
                  + 13)


def test_inventory_path_count():
    assert len(pc.inventory(pc.load_schema())) == INVENTORY_SIZE


def test_state_and_glyph_enums_match_parser():
    inv = pc.inventory(pc.load_schema())
    assert set(inv[f"{NODE}.state"].enum) == set(wbs_parser.STATE_GLYPHS.values())
    assert set(inv[f"{NODE}.glyph"].enum) == set(wbs_parser.STATE_GLYPHS)


def test_est_class_enum_matches_parser():
    # #737: the closed est.class enum is the parser's EST_CLASSES; `tokens` is
    # tok-only, so the enum (and the schema version) does not move.
    inv = pc.inventory(pc.load_schema())
    assert tuple(inv[f"{NODE}.est.class"].enum) == wbs_parser.EST_CLASSES
    assert set(wbs_parser.TOK_CLASSES) - set(wbs_parser.EST_CLASSES) == {"tokens"}


def test_schema_file_is_lf_utf8_without_bom():
    data = pc.SCHEMA_PATH.read_bytes()
    assert not data.startswith(b"\xef\xbb\xbf")
    assert b"\r" not in data
    data.decode("utf-8")



def _counts(leaves=0, estimated=0, derived=0, unestimated=0):
    return {"leaves": leaves, "estimated": estimated,
            "estimated_derived": derived, "unestimated": unestimated}


def _est(raw=None, cls="absent", low=None, high=None, quantity=None, unit=None, src=None):
    return {"raw": raw, "class": cls, "low_hours": low, "high_hours": high,
            "quantity": quantity, "unit": unit, "src": src}


def _node(id_, parent, depth, leaf, line, issue=None, meta=None, est=None, deps=()):
    return {"id": id_, "parent": parent, "depth": depth, "leaf": leaf,
            "text": f"node {id_}", "state": "pending", "glyph": " ",
            "source_line": line, "issue": issue, "meta": meta or {},
            "meta_unknown_keys": [], "est": est or _est(), "satisfies": [],
            "h": None, "depends_on": list(deps), "ready": None}


def _minimal_doc(version="1.0"):
    """A valid one-project, two-node document (a parent and one leaf)."""
    by_state = {s: _counts() for s in wbs_parser.STATE_GLYPHS.values()}
    by_state["pending"] = _counts(leaves=1, estimated=1)
    dep = {"raw": "Issue-2", "scope": "local", "project": "alpha",
           "issue": "Issue-2", "resolved": None}
    leaf = _node("n2", "n1", 2, True, 2, issue="Issue-1",
                 meta={"issue": "Issue-1", "est": "2h", "depends_on": "Issue-2"},
                 est=_est(raw="2h", cls="time", low=2, high=2), deps=[dep])
    return {
        "schema": "devagent-portfolio",
        "schema_version": version,
        "generated_at": "2026-11-04T00:00:00Z",
        "projects": [{
            "project": "alpha", "status": "read", "status_reason": None,
            "wbs_title": "alpha WBS",
            "nodes": [_node("n1", None, 1, False, 1), leaf],
            "issues": [{"issue": "Issue-1", "nodes": ["n2"], "stuck": None,
                        "checklist": "absent", "next_step": None,
                        "next_step_number": None}],
            "rollup": {"by_state": by_state, "remaining": {
                **_counts(leaves=1, estimated=1), "low_hours": 2,
                "high_hours": 2, "non_time": {}}},
        }],
        "parse_report": [],
    }


def _run_cli(*args, isolated=False):
    flags = ["-I", "-S"] if isolated else []
    return subprocess.run([sys.executable, *flags, str(CHECKER), *map(str, args)],
                          capture_output=True, text=True)


def _main(capsys, *args):
    """main() in-process: (exit code, stdout, stderr)."""
    code = pc.main([str(a) for a in args])
    out, err = capsys.readouterr()
    return code, out, err


def _dump(tmp_path, doc, name="doc.json"):
    path = tmp_path / name
    path.write_text(json.dumps(doc), encoding="utf-8")
    return path


def test_minimal_doc_valid():
    assert pc.check(_minimal_doc()) == []


@pytest.mark.parametrize("version", ["2.0", "0.9"])
def test_unknown_major_refused(version):
    with pytest.raises(pc.UnsupportedVersion) as e:
        pc.check(_minimal_doc(version))
    assert str(e.value) == pc.MSG_UNSUPPORTED.format(
        document=version, major=1, reader=READER)
    assert (e.value.document, e.value.reader) == (version, READER)


def test_cli_unknown_major_exit_3(tmp_path, capsys):
    code, out, err = _main(capsys, _dump(tmp_path, _minimal_doc("2.0")))
    assert (code, out) == (3, "")
    assert "2.0" in err and READER in err


MISSING = object()


@pytest.mark.parametrize("value", [MISSING, 1.0, "1", "1.0.0", "01.0", ""],
                         ids=["missing", "1.0-number", "1", "1.0.0", "01.0", "empty"])
def test_bad_version_forms(value):
    doc = _minimal_doc()
    if value is MISSING:
        del doc["schema_version"]
        expected = pc.MSG_NO_VERSION
    else:
        doc["schema_version"] = value
        expected = pc.MSG_BAD_VERSION.format(value=value)
    assert pc.check(doc) == [expected]


@pytest.mark.parametrize("doc", [None, [], "x"], ids=["null", "list", "string"])
def test_not_object(doc, tmp_path, capsys):
    assert pc.check(doc) == [pc.MSG_NOT_OBJECT]
    assert _main(capsys, _dump(tmp_path, doc)) == (
        1, "", f"portfolio-check: {pc.MSG_NOT_OBJECT}\n")


def test_not_portfolio_id():
    doc = _minimal_doc()
    doc["schema"] = "something-else"
    assert pc.check(doc) == [pc.MSG_NOT_PORTFOLIO.format(value="something-else")]


READ_REFUSALS = {
    "nan": b'{"a": NaN}',
    "infinity": b'{"a": Infinity}',
    "dup-key": b'{"a": 1, "a": 2}',
    "5000-digit-int": b'{"a": ' + b"9" * 5000 + b"}",
    "latin1-bytes": '{"a": "café"}'.encode("latin-1"),
    "bom": b'\xef\xbb\xbf{"a": 1}',
    "truncated": b'{"a": ',
    "deep-nesting": b'{"a": ' + b"[" * 100000 + b"]" * 100000 + b"}",
    "huge-exponent": b'{"a": 1e400}',
}


@pytest.mark.parametrize("name", list(READ_REFUSALS))
def test_read_refusals(name, tmp_path, capsys):
    path = tmp_path / "doc.json"
    path.write_bytes(READ_REFUSALS[name])
    code, out, err = _main(capsys, path)
    assert (code, out) == (2, "")
    assert err.startswith(f"portfolio-check: cannot read {path}: ")


def test_read_document_positive_control(tmp_path):
    path = tmp_path / "doc.json"
    path.write_bytes('{"a": "café", "b": -1.5e3}'.encode("utf-8"))
    assert pc.read_document(path) == {"a": "café", "b": -1500.0}


def test_cli_usage_exit_2(tmp_path, capsys):
    good = _dump(tmp_path, _minimal_doc())
    assert _main(capsys) == (2, "", pc.USAGE + "\n")
    for args in ([good, good], [tmp_path / "missing.json"]):
        code, out, _ = _main(capsys, *args)
        assert (code, out) == (2, ""), args


def test_cli_valid_exit_0_silent(tmp_path):
    r = _run_cli(_dump(tmp_path, _minimal_doc(READER)))
    assert (r.returncode, r.stdout, r.stderr) == (0, "", "")


def _plant_unknown_fields(doc):
    p = doc["projects"][0]
    leaf = p["nodes"][1]
    doc["x_top"] = 1
    p["x_project"] = 1
    leaf["x_node"] = 1
    leaf["est"]["x_est"] = 1
    leaf["depends_on"][0]["x_dep"] = 1
    p["issues"][0]["x_issue"] = 1
    p["rollup"]["x_rollup"] = 1
    return doc


PLANTED_PATHS = [
    "$.x_top", "$.projects[0].x_project", "$.projects[0].nodes[1].x_node",
    "$.projects[0].nodes[1].est.x_est",
    "$.projects[0].nodes[1].depends_on[0].x_dep",
    "$.projects[0].issues[0].x_issue", "$.projects[0].rollup.x_rollup",
]


NEWER = f"1.{pc.parse_version(READER)[1] + 1}"   # one minor above this reader, at every bump


def test_newer_minor_ignores_unknown_fields(tmp_path, capsys):
    doc = _plant_unknown_fields(_minimal_doc(NEWER))
    assert pc.check(doc) == []
    assert _main(capsys, _dump(tmp_path, doc)) == (
        0, "", "portfolio-check: " + pc.MSG_NEWER_MINOR.format(
            document=NEWER, reader=READER) + "\n")


def test_newer_minor_still_validates_known_fields():
    doc = _minimal_doc(NEWER)
    _leaf(doc)["depth"] = "2"
    del doc["projects"][0]["status"]
    assert sorted(pc.check(doc)) == sorted([
        f"{LEAF_PATH}.depth: expected integer, got string",
        "$.projects[0]: missing required field status"])


def test_same_minor_unknown_fields_are_errors():
    errors = pc.check(_plant_unknown_fields(_minimal_doc(READER)))
    assert sorted(errors) == sorted(f"{p}: unknown field" for p in PLANTED_PATHS)


def test_older_minor_document_reads():
    schema = _schema()
    schema["version"] = "1.2"
    schema["$defs"]["Node"]["properties"]["note"] = {"type": "string"}
    assert pc.check(_minimal_doc("1.0"), schema) == []


def _leaf(doc):
    return doc["projects"][0]["nodes"][1]


LEAF_PATH = "$.projects[0].nodes[1]"


def test_type_edges():
    cases = [
        ("source_line", True, f"{LEAF_PATH}.source_line: expected integer, got boolean"),
        ("depth", 1.0, f"{LEAF_PATH}.depth: expected integer, got number"),
        ("h", "3", f"{LEAF_PATH}.h: expected integer|null, got string"),
    ]
    for field, value, expected in cases:
        doc = _minimal_doc()
        _leaf(doc)[field] = value
        assert pc.check(doc) == [expected], field
    doc = _minimal_doc()
    _leaf(doc)["est"]["low_hours"] = 1
    _leaf(doc)["est"]["high_hours"] = 1.5
    assert pc.check(doc) == []


def test_enum_bounds_required():
    doc = _minimal_doc()
    _leaf(doc)["est"]["class"] = "quantity"
    assert pc.check(doc) == [
        f"{LEAF_PATH}.est.class: 'quantity' is not one of "
        '"absent", "placeholder", "time", "non-time", "unparseable"']
    doc = _minimal_doc()
    _leaf(doc)["h"] = 5
    assert pc.check(doc) == [f"{LEAF_PATH}.h: 5 is outside 0..4"]
    doc = _minimal_doc()
    del doc["projects"][0]["status"]
    assert pc.check(doc) == ["$.projects[0]: missing required field status"]


def test_reserved_slot_must_be_null():
    doc = _minimal_doc(READER)
    doc["projects"][0]["lanes"] = {}
    assert pc.check(doc) == [
        f"$.projects[0].lanes: reserved slot must be null in schema {READER}"]
    # A minor newer than the reader's (#963: derived, so a re-bump moves no pin).
    doc = _minimal_doc(f"1.{pc.parse_version(READER)[1] + 1}")
    doc["projects"][0]["lanes"] = {}
    assert pc.check(doc) == []
    doc = _minimal_doc()
    doc["projects"][0]["lanes"] = None
    assert pc.check(doc) == []


def test_meta_values_shape():
    for bad, expected in ((3, "meta.k: expected string|array, got integer"),
                          ([1], "meta.k[0]: expected string, got integer")):
        doc = _minimal_doc()
        _leaf(doc)["meta"]["k"] = bad
        assert pc.check(doc) == [f"{LEAF_PATH}.{expected}"]
    for good in ([], "x"):
        doc = _minimal_doc()
        _leaf(doc)["meta"]["k"] = good
        assert pc.check(doc) == []



def _example():
    return pc.read_document(EXAMPLE)


def _project(doc, name):
    return next(p for p in doc["projects"] if p["project"] == name)


def test_example_valid(capsys):
    assert pc.check(_example()) == []
    assert _main(capsys, EXAMPLE) == (0, "", "")


def test_example_covers_ac_shapes():
    doc = _example()
    read = [p for p in doc["projects"] if p["status"] == "read"]
    issue_sets = [{i["issue"] for i in p["issues"]} for p in read]
    assert len(read) >= 2 and set.intersection(*issue_sets[:2])
    alpha = _project(doc, "alpha")
    nodes = [n for p in read for n in p["nodes"]]
    leaves = [n for n in nodes if n["leaf"]]
    assert any(len(i["nodes"]) >= 2 for i in alpha["issues"])
    assert any(n["issue"] is None for n in leaves)
    assert {n["est"]["class"] for n in leaves} == {
        "absent", "placeholder", "time", "non-time", "unparseable"}
    assert any(p["status"] == "no_wbs" for p in doc["projects"])
    assert doc["parse_report"] == []
    deps = [d for n in nodes for d in n["depends_on"]]
    assert any(d["scope"] == "foreign" for d in deps)
    assert any(d["scope"] == "local" and ":" in d["raw"] for d in deps)
    issues = [i for p in read for i in p["issues"]]
    assert any(i["stuck"] is not None for i in issues)
    assert any(i["next_step"] is not None for i in issues)
    assert any(isinstance(n["meta"].get("satisfies"), str) and n["satisfies"]
               for n in nodes)
    assert any(isinstance(n["h"], int) for n in nodes)
    assert any(n["h"] is None and "h" in n["meta"] for n in nodes)
    assert any(n["est"]["class"] == "time" and n["est"]["src"] == "derived"
               for n in leaves)
    assert any(not n["leaf"] and n["est"]["raw"] is not None for n in nodes)


def test_example_rollup_literals():
    # Hand-worked from the example: only `time` counts as estimated, `pr`
    # is unestimated, and the parent's 10.5pr is never summed.
    rollup = _project(_example(), "alpha")["rollup"]
    assert rollup["remaining"] == {
        "leaves": 6, "estimated": 1, "estimated_derived": 1, "unestimated": 4,
        "low_hours": 6, "high_hours": 6, "non_time": {"pr": 48}}
    assert rollup["by_state"]["done"] == {
        "leaves": 1, "estimated": 1, "estimated_derived": 0, "unestimated": 0}


def test_example_validates_with_jsonschema_if_installed():
    jsonschema = pytest.importorskip("jsonschema")
    if not hasattr(jsonschema, "Draft202012Validator"):
        pytest.skip(f"jsonschema {jsonschema.__version__} predates 2020-12")
    validator = jsonschema.Draft202012Validator(pc.load_schema())
    validator.validate(_example())


# Digest of every committed history snapshot. A past snapshot never changes;
# a version bump adds a file and a line here.
HISTORY_SHA256 = {
    "1.0": "782fe9fab59ab9b01f41518a683e9eb0f0c97aa8ecba288d6789b3c20d11c9a0",
    "1.1": "ef429e036cfb62e218e62a8e37d1a50a7297f40edf6c93c0c9958660ce58e30d",
    "1.2": "e5cf0848e8973acbe7fb99d2a95c3046a9066ec5ce73104b805d7a0bdb6fdb0a",
    "1.3": "d09bcac49a609a8319b900de8ac3030c362fc53b89b573339e20c842460d7dd6",
    "1.4": "7a669b01dc808b292b05be2317a95aad67c6d3b9e2d0181460d2bb0546629df2",
    "1.5": "a4fe8218ee0faf45b1f9694a3f80aef32f443abf09668c112cfccc0d9e84ca23",
    "1.6": "d3e32123fb09ed67e599be3993be1c1c6be226e1d75e69e10c599940eb92a982",
    "1.7": "dbc22b022099a9e50bf897af76e14a93bafb51adcf101072583671756cc14ef8",
    "1.8": "3ac3775afba1305472f2daff45c871a2278df009810d6f3065fab140870020a9",
}


def _snapshots():
    files = sorted(HISTORY.glob("*.json"), key=lambda f: pc.parse_version(f.stem))
    return [(f.stem, f) for f in files]


def test_history_current_version_snapshot():
    live = pc.load_schema()
    snapshot = HISTORY / f"{live['version']}.json"
    remedy = ("the schema changed without a version bump: bump `version` in "
              "scripts/lib/portfolio-schema.json and add its snapshot to "
              "tests/fixtures/portfolio/schema-history/")
    assert snapshot.is_file(), remedy
    assert pc.inventory(pc.load_schema(snapshot)) == pc.inventory(live), remedy


def test_history_digests_pinned():
    present = {v: f for v, f in _snapshots()}
    assert set(present) == set(HISTORY_SHA256)
    for version, path in present.items():
        assert hashlib.sha256(path.read_bytes()).hexdigest() == HISTORY_SHA256[version], version


def test_history_consecutive_compatible():
    chain = [pc.load_schema(f) for _, f in _snapshots()] + [pc.load_schema()]
    pairs = 0
    for old, new in zip(chain, chain[1:]):
        if pc.parse_version(old["version"])[0] == pc.parse_version(new["version"])[0]:
            assert pc.compat_violations(old, new) == [], (old["version"], new["version"])
            pairs += 1
    assert pairs >= 1


def _segments(path):
    out = []
    for part in path.split("."):
        name = part.rstrip("[]{}")
        if name:
            out.append(name)
        out.extend(part[len(name):][i:i + 2] for i in range(0, len(part) - len(name), 2))
    return out


def _spec_at(schema, path):
    """(container, name): the object schema holding `path`'s last segment,
    following $ref into $defs."""
    defs = schema["$defs"]
    *walk, last = _segments(path)
    node = schema
    for seg in walk:
        node = pc._resolve(node, defs)
        if seg == "[]":
            node = node["items"]
        elif seg == "{}":
            node = node["additionalProperties"]
        else:
            node = node["properties"][seg]
    return pc._resolve(node, defs), last


def _rename(path, new_name):
    def edit(schema):
        node, name = _spec_at(schema, path)
        node["properties"][new_name] = node["properties"].pop(name)
        if name in node.get("required", []):
            node["required"] = [new_name if r == name else r for r in node["required"]]
    return edit


def _remove(path):
    def edit(schema):
        node, name = _spec_at(schema, path)
        del node["properties"][name]
        node["required"] = [r for r in node.get("required", []) if r != name]
    return edit


def _set(path, **changes):
    def edit(schema):
        node, name = _spec_at(schema, path)
        field = node["properties"][name]
        for key, value in changes.items():
            if value is None:
                field.pop(key, None)
            else:
                field[key] = value
    return edit


def _add(path, required=False):
    def edit(schema):
        node, name = _spec_at(schema, path)
        node["properties"][name] = {"type": "string"}
        if required:
            node["required"].append(name)
    return edit


def _drop_required(path):
    def edit(schema):
        node, name = _spec_at(schema, path)
        node["required"].remove(name)
    return edit


def _define_actuals(schema):
    node, name = _spec_at(schema, "projects[].issues[].actuals")
    slot = node["properties"][name]
    del slot["x-reserved"]
    slot["additionalProperties"] = False
    slot["properties"] = {"agent_hours": {"type": "number"}}


def _declare_meta_issue(schema):
    # A field under an open (additionalProperties-schema) object: a 1.0 reader
    # checks every meta value against meta{}, so a 1.1 document breaks it.
    node, name = _spec_at(schema, "projects[].nodes[].meta")
    node["properties"][name]["properties"] = {"issue": {"type": "integer"}}


def _open_dep(schema):
    schema["$defs"]["Dep"]["additionalProperties"] = True


EST_CLASS = "projects[].nodes[].est.class"
GUARD_ROWS = [
    # (row id, target path, edit, version, expected violations)
    ("M1", "projects[].nodes[].text", _rename("projects[].nodes[].text", "title"), "1.0", [
        pc.COMPAT_REMOVED.format(path="projects[].nodes[].text"),
        pc.COMPAT_REQUIRED.format(path="projects[].nodes[].title"),
        pc.COMPAT_NO_BUMP.format(path="projects[].nodes[].title")]),
    ("M1-major", "projects[].nodes[].text",
     _rename("projects[].nodes[].text", "title"), "2.0", []),
    ("M2", "projects[].issues[].next_step",
     _remove("projects[].issues[].next_step"), "1.0", [
         pc.COMPAT_REMOVED.format(path="projects[].issues[].next_step")]),
    ("M2-major", "projects[].issues[].next_step",
     _remove("projects[].issues[].next_step"), "2.0", []),
    ("M3", "projects[].nodes[].source_line",
     _set("projects[].nodes[].source_line", type="string", minimum=None), "1.0", [
         pc.COMPAT_CHANGED.format(attr="types", path="projects[].nodes[].source_line"),
         pc.COMPAT_CHANGED.format(attr="bounds", path="projects[].nodes[].source_line")]),
    ("M3-major", "projects[].nodes[].source_line",
     _set("projects[].nodes[].source_line", type="string", minimum=None), "2.0", []),
    ("M4", "projects[].nodes[].text",
     _set("projects[].nodes[].text", type=["string", "null"]), "1.1", [
         pc.COMPAT_CHANGED.format(attr="types", path="projects[].nodes[].text")]),
    ("M5", "projects[].status", _drop_required("projects[].status"), "1.1", [
        pc.COMPAT_CHANGED.format(attr="required", path="projects[].status")]),
    ("M6", EST_CLASS, _set(EST_CLASS, enum=["absent", "placeholder", "time", "non-time",
                                            "unparseable", "guess"]), "1.1", [
        pc.COMPAT_CHANGED.format(attr="enum", path=EST_CLASS)]),
    ("M7", "projects[].nodes[].h", _set("projects[].nodes[].h", maximum=5), "1.1", [
        pc.COMPAT_CHANGED.format(attr="bounds", path="projects[].nodes[].h")]),
    ("M8", "projects[].nodes[]", _add("projects[].nodes[].note"), "1.1", []),
    ("M9", "projects[].nodes[]", _add("projects[].nodes[].note"), "1.0", [
        pc.COMPAT_NO_BUMP.format(path="projects[].nodes[].note")]),
    ("M10", "projects[].nodes[]", _add("projects[].nodes[].note", required=True), "1.1", [
        pc.COMPAT_REQUIRED.format(path="projects[].nodes[].note")]),
    ("M11", "schema_version", _rename("schema_version", "schema_rev"), "1.1", [
        pc.COMPAT_REMOVED.format(path="schema_version"),
        pc.COMPAT_REQUIRED.format(path="schema_rev")]),
    ("M12", "projects[].issues[].actuals", _define_actuals, "1.1", []),
    ("M13", "schema_version", lambda schema: None, "0.9", [
        pc.COMPAT_BACKWARDS.format(old="1.0", new="0.9")]),
    ("M14", "projects[].nodes[].meta", _declare_meta_issue, "1.1", [
        pc.COMPAT_OPEN.format(path="projects[].nodes[].meta.issue")]),
    ("M15", "projects[].nodes[].depends_on[]", _open_dep, "1.1", [
        pc.COMPAT_CHANGED.format(attr="additional", path="projects[].nodes[].depends_on[]")]),
    ("M16", "projects[].nodes[].ready",
     _set("projects[].nodes[].ready", **{"x-reserved": "#999"}), "1.1", [
         pc.COMPAT_CHANGED.format(attr="reserved", path="projects[].nodes[].ready")]),
    ("M17", "projects[].issues[].actuals", _define_actuals, "1.0", [
        pc.COMPAT_NO_BUMP.format(path="projects[].issues[].actuals"),
        pc.COMPAT_NO_BUMP.format(path="projects[].issues[].actuals.agent_hours")]),
]


@pytest.mark.parametrize("row", GUARD_ROWS, ids=[r[0] for r in GUARD_ROWS])
def test_guard_mutation(row):
    _, _, edit, version, expected = row
    baseline = pc.load_schema(HISTORY / "1.0.json")
    # Each row edits the baseline snapshot itself, so a later minor's own
    # additions to the live schema never leak into a row's expected list.
    mutated = copy.deepcopy(baseline)
    edit(mutated)
    mutated["version"] = version
    assert sorted(pc.compat_violations(baseline, mutated)) == sorted(expected)


def test_guard_open_true_holder_addition_is_additive():
    # A slot defined at 1.1 that keeps additionalProperties true; a field
    # declared under it at 1.2 is accepted by a 1.1 reader, so no major bump.
    old = _schema()
    slot = _spec_at(old, "projects[].lanes")[0]["properties"]["lanes"]
    del slot["x-reserved"]
    old["version"] = "1.1"
    new = copy.deepcopy(old)
    _spec_at(new, "projects[].lanes")[0]["properties"]["lanes"]["properties"] = {
        "b": {"type": "string"}}
    new["version"] = "1.2"
    assert pc.compat_violations(old, new) == []


def test_guard_rows_target_real_paths():
    inv = pc.inventory(pc.load_schema())
    # A floor, not a pin: an emptied parametrize list skips rather than fails.
    assert len(GUARD_ROWS) >= 20
    for row_id, target, *_ in GUARD_ROWS:
        assert target in inv, row_id



def test_checker_imports_stdlib_only():
    stdlib = getattr(sys, "stdlib_module_names", None)
    if stdlib is None:
        pytest.skip("needs Python 3.10+ (sys.stdlib_module_names)")
    tree = ast.parse(CHECKER.read_text(encoding="utf-8"))
    modules = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            modules.update(alias.name.split(".")[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom):
            modules.add(node.module.split(".")[0])
    assert modules, "no imports found: the walk saw nothing"
    assert modules <= set(stdlib) | {"__future__"}, modules - set(stdlib)


def test_checker_runs_isolated():
    r = _run_cli(EXAMPLE, isolated=True)
    assert (r.returncode, r.stdout, r.stderr) == (0, "", "")



def _doc_text():
    return DOC.read_text(encoding="utf-8")


def test_doc_lists_every_schema_field():
    text = _doc_text()
    inv = pc.inventory(pc.load_schema())
    found = [p for p in inv if f"`{p}`" in text]
    assert sorted(set(inv) - set(found)) == []
    assert len(inv) == INVENTORY_SIZE


def test_doc_states_version_rules_verbatim():
    description = pc.load_schema()["description"]
    rules = re.findall(r"\((\d)\) (.*?)(?= \(\d\) |$)", description)
    assert [n for n, _ in rules] == ["1", "2", "3", "4", "5", "6", "7"]
    text = _doc_text()
    for number, rule in rules:
        assert f"{number}. {rule}" in text, number


def test_doc_states_usage_and_exit_codes():
    text = _doc_text()
    assert pc.USAGE in text
    for code in "0123":
        assert re.search(rf"^\| `{code}` \|", text, re.M), code


def test_spec_13_points_at_schema_doc():
    spec = SPEC.read_text(encoding="utf-8")
    section = spec[spec.index("\n## 13."):spec.index("\n## 14.")]
    assert "docs/portfolio-schema.md" in section


# --- #735: the actuals slot, the project field and the top-level object (1.3)

SLOT = "projects[].issues[].actuals"
PFIELD = "projects[].actuals"


def _tokens(total=12.5):
    return {"main": 10.0, "subagents": 2.5, "total": total,
            "raw": [{"model": "claude-a", "input": 10, "cache_read": 0, "cache_write_5m": 2,
                     "cache_write_1h": 0, "output": 0}]}


def _session(sid="S1"):
    return {"host": "h1", "cwd_slug": "-work-alpha", "session": sid}


def _filled_slot():
    return {
        "milestones": [{"at": "2026-11-01T10:00:00Z", "event": "opened", "source": "tracker"}],
        "sessions": [_session()],
        "time": {"agent_busy_s": 60.0, "agent_wall_s": 50.0, "operator_s": 5.0,
                 "operator_events": 1, "returns_after_absence": 0, "fallback_events": 0},
        "tokens": _tokens(),
    }


def _filled_project_field():
    return {"overhead": {"rules": {"cwd": 2, "hint": 1}, "sessions": [_session("S2")], "tokens": _tokens()}}


def _filled_top():
    return {"actuals_version": "1.0", "generated_at": "2026-11-23T06:20:00Z",
            "unassigned": [{"cwd": "/home/op", "sessions": [_session("S3")], "tokens": _tokens()}]}


def _filled_doc(version=READER):
    doc = _minimal_doc(version)
    doc["projects"][0]["issues"][0]["actuals"] = _filled_slot()
    doc["projects"][0]["actuals"] = _filled_project_field()
    doc["actuals"] = _filled_top()
    return doc


def test_actuals_slot_is_defined():
    inv = pc.inventory(pc.load_schema())
    for path in (SLOT, PFIELD, "actuals"):
        spec = inv[path]
        assert spec.reserved is None, path
        assert spec.types == frozenset({"object", "null"}), path
        assert spec.required is False, path
        assert spec.additional is False, path
    objects = [p for p, sp in inv.items()
               if p.startswith((SLOT, PFIELD, "actuals")) and "object" in sp.types]
    maps = {f"{SLOT}.time.kinds", f"{SLOT}.tokens.by_model"}
    assert {inv[p].additional for p in maps} == {"schema"}
    assert inv[f"{SLOT}.time.kinds{{}}"].additional is False
    assert all(inv[p].required is False for p in maps)
    assert all(inv[p].additional is False for p in objects if p not in maps), objects
    # slot: itself, milestones[], sessions[], time, tokens, tokens.raw[], and since 1.5
    # (#1281) time.kinds, time.kinds{}, tokens.by_model;
    # project: itself, overhead, rules, sessions[], tokens, raw[];
    # top: itself, unassigned[], its sessions[], tokens, raw[], and since 1.7 (#1272) sources[];
    # slot since 1.8 (#1343): time.spans, its busy[] and waiting[].
    assert len(objects) == 24
    for path in ("time.spans", "milestones[].step", "milestones[].revision"):
        assert inv[f"{SLOT}.{path}"].required is False, path
    assert inv[f"{SLOT}.milestones"].types == frozenset({"array", "null"})
    assert inv[f"{SLOT}.tokens.raw[].input"].types == frozenset({"integer"})
    assert inv[f"{SLOT}.tokens.raw[].input"].minimum == 0
    assert inv[f"{SLOT}.tokens.total"].types == frozenset({"number"})
    assert inv[f"{SLOT}.milestones[].event"].enum is None


def test_actuals_slot_shapes():
    assert pc.check(_filled_doc()) == []
    null_form = _minimal_doc(READER)
    null_form["projects"][0]["issues"][0]["actuals"] = {
        "milestones": None, "sessions": [], "time": None, "tokens": None}
    null_form["projects"][0]["actuals"] = {"overhead": None}
    null_form["actuals"] = None
    assert pc.check(null_form) == []
    at = "$.projects[0].issues[0].actuals"
    cases = [
        (lambda a: a["tokens"].update(total="12.5"), f"{at}.tokens.total: expected number, got string"),
        (lambda a: a["tokens"]["raw"][0].update(input=1.0), f"{at}.tokens.raw[0].input: expected integer, got number"),
        (lambda a: a["time"].update(operator_events=-1), f"{at}.time.operator_events: -1 is outside 0.."),
        (lambda a: a.update(extra=1), f"{at}.extra: unknown field"),
        (lambda a: a.pop("time"), f"{at}: missing required field time"),
    ]
    for edit, message in cases:
        doc = _filled_doc()
        edit(doc["projects"][0]["issues"][0]["actuals"])
        assert pc.check(doc) == [message]


def test_compat_actuals_both_directions():
    old = pc.load_schema(HISTORY / "1.2.json")
    new_doc = _filled_doc()
    # The 1.2 reader reads a 1.3 document: a defined slot and new fields at a newer minor.
    assert pc.check(new_doc, old) == []
    # The live reader reads an old one.
    assert pc.check(_example()) == []
    mislabelled = _filled_doc("1.2")
    errors = pc.check(mislabelled, old)
    assert len(errors) == 3
    assert all(e.endswith(("reserved slot must be null in schema 1.2", ": unknown field")) for e in errors), errors


def test_check_at():
    assert pc.check_at(_filled_slot(), SLOT) == []
    assert pc.check_at(_filled_project_field(), PFIELD) == []
    assert pc.check_at(None, SLOT) == []
    row = _filled_top()["unassigned"][0]
    assert pc.check_at(row, "actuals.unassigned[]") == []
    bad = _filled_slot()
    bad["sessions"][0]["host"] = 1
    assert pc.check_at(bad, SLOT) == ["$.sessions[0].host: expected string, got integer"]
    assert pc.check_at({"x": 1}, PFIELD) == ["$: missing required field overhead", "$.x: unknown field"]
    with pytest.raises(pc.SchemaError):
        pc.check_at({}, "projects[].nope")


# --- #1281, schema 1.5: time.kinds and tokens.by_model on issue slots only

KIND_NAMES = ("model", "tests", "ci", "devagent", "git", "agents", "other")


def _kinds_slot():
    slot = _filled_slot()
    slot["time"]["kinds"] = {k: {"main": 1.0, "subagents": 0.0} for k in KIND_NAMES}
    slot["tokens"]["by_model"] = {"claude-a": 12.5}
    return slot


def test_issue_tokens_def_extends_shared():
    """IssueActualsTokens is ActualsTokens plus by_model (the dialect has no allOf, so it is a copy)."""
    defs = pc.load_schema()["$defs"]
    shared, issue = defs["ActualsTokens"], defs["IssueActualsTokens"]
    for key in ("type", "required", "additionalProperties"):
        assert issue[key] == shared[key], key

    def bare(node):
        if isinstance(node, dict):
            return {k: bare(v) for k, v in node.items() if k != "description"}
        if isinstance(node, list):
            return [bare(v) for v in node]
        return node

    props = dict(issue["properties"])
    assert "by_model" in props
    del props["by_model"]
    assert bare(props) == bare(shared["properties"])
    inv = pc.inventory(pc.load_schema())
    assert f"{SLOT}.tokens.by_model" in inv
    assert f"{PFIELD}.overhead.tokens.by_model" not in inv
    assert "actuals.unassigned[].tokens.by_model" not in inv
    assert not any(p.endswith(".kinds") for p in inv if not p.startswith(SLOT))


def test_issue_kinds_and_by_model_shapes():
    slot = _kinds_slot()
    assert pc.check_at(slot, SLOT) == []
    doc = _filled_doc()
    doc["projects"][0]["issues"][0]["actuals"] = _kinds_slot()
    assert pc.check(doc) == []
    open_set = _kinds_slot()
    open_set["time"]["kinds"]["warp"] = {"main": 2.0, "subagents": 1.0}
    assert pc.check_at(open_set, SLOT) == []
    cases = [
        (lambda s: s["time"]["kinds"]["tests"].pop("subagents"), "$.time.kinds.tests: missing required field subagents"),
        (lambda s: s["time"]["kinds"]["model"].update(main=-1), "$.time.kinds.model.main: -1 is outside 0.."),
        (lambda s: s["time"]["kinds"]["model"].update(x=1), "$.time.kinds.model.x: unknown field"),
        (lambda s: s["time"].update(kinds=None), "$.time.kinds: expected object, got null"),
        (lambda s: s["tokens"]["by_model"].update({"claude-a": "5"}), "$.tokens.by_model.claude-a: expected number, got string"),
    ]
    for change, message in cases:
        bad = _kinds_slot()
        change(bad)
        errors = pc.check_at(bad, SLOT)
        assert len(errors) == 1 and errors[0].startswith(message), (message, errors)


def test_compat_kinds_by_model_both_directions():
    old = pc.load_schema(HISTORY / "1.4.json")
    new_doc = _filled_doc()
    new_doc["projects"][0]["issues"][0]["actuals"] = _kinds_slot()
    # The 1.4 reader reads a 1.5 document carrying both fields (a newer minor's fields are ignored).
    assert pc.check(new_doc, old) == []
    # The live reader reads a slot with neither key (a 1.0-era actuals file) and an old document.
    assert pc.check_at(_filled_slot(), SLOT) == []
    assert pc.check(_example()) == []
    mislabelled = _filled_doc("1.4")
    mislabelled["projects"][0]["issues"][0]["actuals"] = _kinds_slot()
    errors = pc.check(mislabelled, old)
    assert len(errors) == 2, errors
    assert all(e.endswith(": unknown field") for e in errors), errors
    assert any(".time.kinds:" in e for e in errors) and any(".tokens.by_model:" in e for e in errors), errors


# --- #1271, schema 1.6: parse_report[].cause, an open string on actuals_unavailable

def _unavailable_entry(**extra):
    return {"project": "alpha", "source_line": None, "kind": "actuals_unavailable",
            "message": "m", **extra}


def _doc_with_entry(version, entry):
    doc = _minimal_doc(version)
    doc["parse_report"].append(entry)
    return doc


def test_cause_is_an_open_string():
    schema = pc.load_schema()
    spec = pc.inventory(schema)["parse_report[].cause"]
    assert spec.types == frozenset({"string"})
    assert spec.required is False
    assert spec.enum is None
    assert "cause" not in schema["$defs"]["ReportEntry"]["required"]
    for cause in ("missing", "unreadable", "unusable", "stale", "a-later-cause", ""):
        doc = _doc_with_entry(schema["version"], _unavailable_entry(cause=cause))
        assert pc.check(doc, schema) == [], cause
    for bad, got in ((1, "integer"), (None, "null")):
        errors = pc.check(_doc_with_entry(schema["version"], _unavailable_entry(cause=bad)), schema)
        assert len(errors) == 1 and errors[0].endswith(f".cause: expected string, got {got}"), errors


def _before(path):
    """(version, file) of the last snapshot that does not declare `path`: the reader just
    below the minor that added it. Derived from the history, so neither a later bump nor a
    re-bump moves it onto a snapshot that already declares it."""
    snaps = _snapshots()
    first = next(i for i, (_, f) in enumerate(snaps) if path in pc.inventory(pc.load_schema(f)))
    assert first > 0
    return snaps[first - 1]


def test_compat_cause_both_directions():
    schema = pc.load_schema()
    live = schema["version"]
    prev_v, prev_path = _before("parse_report[].cause")
    assert prev_v != live
    old = pc.load_schema(prev_path)
    new_doc = _doc_with_entry(live, _unavailable_entry(cause="missing"))
    # The reader just below cause's minor reads a newer document carrying it (its fields are ignored).
    assert pc.check(new_doc, old) == []
    # AC5's literal limb: the 1.4 snapshot's reader also reads it.
    assert pc.check(new_doc, pc.load_schema(HISTORY / "1.4.json")) == []
    # The live reader reads its own document, and an older one without cause.
    assert pc.check(new_doc, schema) == []
    assert pc.check(_doc_with_entry(prev_v, _unavailable_entry()), schema) == []
    # Negative control: the same entry labelled below cause's minor is an unknown field there.
    mislabelled = _doc_with_entry(prev_v, _unavailable_entry(cause="missing"))
    assert pc.check(mislabelled, old) == ["$.parse_report[0].cause: unknown field"]


# --- #1272, schema 1.7: the top-level actuals' sources and hosts

def _filled_doc_with_sources(version=READER):
    doc = _filled_doc(version)
    doc["actuals"]["sources"] = [{"source": "archive", "project": None, "status": "ok"},
                                 {"source": "tracker", "project": "alpha", "status": "missing"}]
    doc["actuals"]["hosts"] = ["h1", "local"]
    return doc


def test_sources_and_hosts_shape():
    schema = pc.load_schema()
    inv = pc.inventory(schema)
    for path in ("actuals.sources", "actuals.hosts"):
        assert inv[path].types == frozenset({"array"}), path
        assert inv[path].required is False, path
        assert path.split(".")[1] not in schema["properties"]["actuals"]["required"], path
    assert inv["actuals.sources[]"].additional is False
    assert inv["actuals.sources[].source"].types == frozenset({"string"})
    assert inv["actuals.sources[].source"].enum is None
    assert inv["actuals.sources[].project"].types == frozenset({"string", "null"})
    assert inv["actuals.sources[].status"].enum == pc.ACTUALS_SOURCE_STATUSES
    assert inv["actuals.hosts[]"].types == frozenset({"string"})
    assert pc.check(_filled_doc_with_sources()) == []
    bad = _filled_doc_with_sources()
    bad["actuals"]["sources"][0]["status"] = "read"
    assert pc.check(bad) == ['$.actuals.sources[0].status: \'read\' is not one of "ok", "missing"']
    bad = _filled_doc_with_sources()
    bad["actuals"]["sources"][0]["detail"] = "/x"
    assert pc.check(bad) == ["$.actuals.sources[0].detail: unknown field"]
    bad = _filled_doc_with_sources()
    bad["actuals"]["hosts"] = [1]
    (error,) = pc.check(bad)
    assert error.endswith(".hosts[0]: expected string, got integer")


def test_compat_sources_hosts_both_directions():
    live = pc.load_schema()["version"]
    prev_v, prev_path = _before("actuals.sources")
    assert prev_v != live
    old = pc.load_schema(prev_path)
    new_doc = _filled_doc_with_sources(live)
    # The reader just below, and the first reader of a top-level actuals (1.3), ignore the new fields.
    assert pc.check(new_doc, old) == []
    assert pc.check(new_doc, pc.load_schema(HISTORY / "1.3.json")) == []
    # The live reader reads its own document, and an older one without them.
    assert pc.check(new_doc) == []
    assert pc.check(_filled_doc(prev_v)) == []
    # Negative control: labelled below their minor, both are unknown fields there.
    assert pc.check(_filled_doc_with_sources(prev_v), old) == [
        "$.actuals.sources: unknown field", "$.actuals.hosts: unknown field"]


# --- #1343, schema 1.8: time.spans, and step and revision on milestone rows

def _spans_slot():
    slot = _filled_slot()
    slot["time"]["spans"] = {
        "busy": [{"host": "h1", "start": "2026-11-02T14:02:11Z", "end": "2026-11-02T14:40:03Z"}],
        "waiting": [{"host": "h2", "start": "2026-11-02T14:40:03Z", "end": "2026-11-02T15:10:30Z"}]}
    slot["milestones"].append({"at": "2026-11-02 09:15", "event": "step_done", "source": "Issue-4/checklist.md:31",
                               "step": "draft", "revision": 2})
    return slot


def _spans_doc(version=READER):
    doc = _filled_doc(version)
    doc["projects"][0]["issues"][0]["actuals"] = _spans_slot()
    return doc


def test_issue_spans_and_step_shapes():
    assert pc.check(_spans_doc()) == []
    empty = _spans_slot()
    empty["time"]["spans"] = {"busy": [], "waiting": []}
    assert pc.check_at(empty, SLOT) == []
    n = len(_spans_slot()["milestones"]) - 1
    cases = [
        (lambda s: s["time"]["spans"]["busy"][0].pop("host"), "$.time.spans.busy[0]: missing required field host"),
        (lambda s: s["time"]["spans"]["waiting"][0].update(text="x"), "$.time.spans.waiting[0].text: unknown field"),
        (lambda s: s["time"]["spans"].pop("waiting"), "$.time.spans: missing required field waiting"),
        (lambda s: s["time"].update(spans=None), "$.time.spans: expected object, got null"),
        (lambda s: s["time"]["spans"]["busy"][0].update(start=1), "$.time.spans.busy[0].start: expected string, got integer"),
        (lambda s: s["milestones"][n].update(revision="2"), f"$.milestones[{n}].revision: expected integer, got string"),
        (lambda s: s["milestones"][n].update(revision=-1), f"$.milestones[{n}].revision: -1 is outside 0.."),
    ]
    for change, message in cases:
        bad = _spans_slot()
        change(bad)
        errors = pc.check_at(bad, SLOT)
        assert len(errors) == 1 and errors[0].startswith(message), (message, errors)


def test_compat_spans_both_directions():
    live = pc.load_schema()["version"]
    prev_v, prev_path = _before(f"{SLOT}.time.spans")
    assert prev_v != live
    old = pc.load_schema(prev_path)
    # The reader just below ignores the new fields of a newer minor.
    assert pc.check(_spans_doc(live), old) == []
    # The live reader reads its own document, and an older one without them.
    assert pc.check(_spans_doc(live)) == []
    assert pc.check(_filled_doc(prev_v)) == []
    # Negative control: labelled below their minor, all three are unknown fields there.
    errors = pc.check(_spans_doc(prev_v), old)
    assert len(errors) == 3 and all(e.endswith(": unknown field") for e in errors), errors
    assert {e.rsplit(":", 1)[0].rsplit(".", 1)[1] for e in errors} == {"spans", "step", "revision"}, errors


def _actuals_doc():
    return {
        "actuals_version": "1.0", "generated_at": "2026-11-23T06:20:00Z",
        "inputs": {"archive": None, "hosts": ["local"], "project": None},
        "issues": [{"project": "alpha", "issue": "Issue-1", "actuals": _filled_slot()}],
        "projects": [{"project": "alpha", "actuals": _filled_project_field()}],
        "unassigned": [_filled_top()["unassigned"][0]],
        "sources": [], "time_rule": {"attention_cap_s": 900.0, "idle_gap_s": 300.0, "tool_gap_s": 3600.0},
    }


def test_actuals_usable():
    assert pc.ACTUALS_READER == "1.2"
    assert pc.actuals_usable(_actuals_doc()) is None
    assert pc.actuals_usable(None) == "not a JSON object"
    assert pc.actuals_usable([]) == "not a JSON object"
    cases = [
        (lambda d: d.update(actuals_version="1"), "actuals_version '1' is not MAJOR.MINOR"),
        (lambda d: d.update(actuals_version="2.0"), "actuals_version 2.0 is not major 1"),
        (lambda d: d.update(actuals_version="1.3"), "actuals_version 1.3 is newer than this reader (1.2)"),
        (lambda d: d.update(generated_at="2026-11-23 06:20:00"),
         "generated_at '2026-11-23 06:20:00' is not YYYY-MM-DDTHH:MM:SSZ"),
        (lambda d: d["inputs"].update(project="alpha"), "inputs.project is 'alpha': a one-project document"),
        (lambda d: d.update(inputs=[]), "inputs is not an object"),
        (lambda d: d.update(issues={}), "issues is not a list of objects"),
        (lambda d: d["projects"].append(3), "projects is not a list of objects"),
        (lambda d: d["issues"][0].update(issue=4), "issues[0]: project and issue must be strings"),
        (lambda d: d["issues"].append(d["issues"][0]), "issues[1]: alpha/Issue-1 appears twice"),
        (lambda d: d["projects"].append(d["projects"][0]), "projects[1]: alpha appears twice"),
        (lambda d: d["unassigned"][0].update(cwd=None), "unassigned[0]: cwd must be a string"),
        (lambda d: d["issues"][0].pop("actuals"), "issues[0]: missing actuals"),
        (lambda d: d["issues"][0]["actuals"]["tokens"].update(total="x"),
         "issues[0].actuals.tokens.total: expected number, got string"),
        (lambda d: d["projects"][0]["actuals"].pop("overhead"),
         "projects[0].actuals: missing required field overhead"),
        (lambda d: d["unassigned"][0].update(extra=1), "unassigned[0].extra: unknown field"),
    ]
    for edit, detail in cases:
        doc = _actuals_doc()
        edit(doc)
        assert pc.actuals_usable(doc) == detail, detail


def _with_source_row(**changes):
    """An edit that gives the document one valid sources row, changed; a MISSING value removes the key."""
    def edit(d):
        row = {"source": "archive", "project": None, "status": "ok", "detail": "/x", **changes}
        d["sources"] = [{k: v for k, v in row.items() if v is not MISSING}]
    return edit


_HOSTS_BAD = "inputs.hosts is not a list of strings"
_SOURCES_BAD = "sources is not a list of objects"
_STATUS_BAD = "sources[0]: status must be ok or missing"


@pytest.mark.parametrize("edit, reason", [
    pytest.param(lambda d: d["inputs"].update(hosts="h1"), _HOSTS_BAD, id="hosts-string"),
    pytest.param(lambda d: d["inputs"].update(hosts=["h1", 2]), _HOSTS_BAD, id="hosts-int-item"),
    pytest.param(lambda d: d["inputs"].pop("hosts"), _HOSTS_BAD, id="hosts-absent"),
    pytest.param(lambda d: d.update(sources={}), _SOURCES_BAD, id="sources-object"),
    pytest.param(lambda d: d.update(sources=[3]), _SOURCES_BAD, id="sources-int-item"),
    pytest.param(lambda d: d.pop("sources"), _SOURCES_BAD, id="sources-absent"),
    pytest.param(_with_source_row(source=MISSING), "sources[0]: missing source", id="no-source"),
    pytest.param(_with_source_row(project=MISSING), "sources[0]: missing project", id="no-project"),
    pytest.param(_with_source_row(status=MISSING), "sources[0]: missing status", id="no-status"),
    pytest.param(_with_source_row(source=1), "sources[0]: source must be a string", id="source-int"),
    pytest.param(_with_source_row(project=2), "sources[0]: project must be a string or null", id="project-int"),
    pytest.param(_with_source_row(status="read"), _STATUS_BAD, id="status-other"),
    pytest.param(_with_source_row(status=None), _STATUS_BAD, id="status-null"),
    pytest.param(_with_source_row(status=[]), _STATUS_BAD, id="status-list"),
    pytest.param(_with_source_row(status={}), _STATUS_BAD, id="status-object"),
])
def test_actuals_usable_sources_hosts(edit, reason):
    """#1272: the shapes the portfolio reads from sources and inputs.hosts."""
    doc = _actuals_doc()
    edit(doc)
    assert pc.actuals_usable(doc) == reason


def test_actuals_usable_names_the_bad_source_row():
    doc = _actuals_doc()
    good = {"source": "archive", "project": None, "status": "ok"}
    doc["sources"] = [good, {**good, "status": "read"}]
    assert pc.actuals_usable(doc) == "sources[1]: status must be ok or missing"


@pytest.mark.parametrize("changes", [
    {"detail": MISSING}, {"detail": None}, {"detail": 3}, {"detail": {"a": 1}}, {"detail": ["x"]},
    {"project": "alpha"}, {"project": None},
], ids=["no-detail", "null", "int", "object", "list", "string-project", "null-project"])
def test_actuals_usable_ignores_detail(changes):
    doc = _actuals_doc()
    _with_source_row(**changes)(doc)
    assert pc.actuals_usable(doc) is None


def _example_block():
    text = _doc_text()
    start, end = "<!-- actuals-example:start -->", "<!-- actuals-example:end -->"
    assert text.count(start) == 1 and text.count(end) == 1
    return text[text.index(start):text.index(end)]


def test_doc_actuals_example_validates():
    blocks = re.findall(r"```json\n(.*?)```", _example_block(), re.S)
    assert len(blocks) == 2
    filled, null_form = (json.loads(b) for b in blocks)
    assert filled["tokens"] is not None and filled["milestones"]
    assert "kinds" in filled["time"] and "by_model" in filled["tokens"]
    assert filled["time"]["spans"]["busy"] and filled["time"]["spans"]["waiting"]
    assert any("step" in m and "revision" in m for m in filled["milestones"])
    assert null_form == {"milestones": None, "sessions": [], "time": None, "tokens": None}
    for slot in (filled, null_form):
        assert pc.check_at(slot, SLOT) == []
