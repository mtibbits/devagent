"""#795 — `_toml.py get-many <file> <dotted>...`: many `get` lookups in one parse.

Each record must equal what `get <file> <dotted>` prints, so the differential
leg builds its expected bytes from one real `get` run per key, never from a
copy of the lookup. Runs the CLI as a SUBPROCESS and asserts on raw pipe bytes,
as test_toml_windows_io.py does, so the LF/UTF-8 leg has its teeth on Windows.

Framework-agnostic: pytest collects `test_*`; a `__main__` runner runs it under
bare `python3`.
"""

import pathlib
import subprocess
import sys
import tempfile

_TOML = str(pathlib.Path(__file__).resolve().parent.parent / "scripts" / "lib" / "_toml.py")


def _run(*args):
    # timeout so a hung _toml.py fails this one test instead of hanging the suite
    return subprocess.run([sys.executable, _TOML, *args], capture_output=True, timeout=30)


def _write(d, text):
    f = pathlib.Path(d) / "c.toml"
    f.write_bytes(text.encode("utf-8"))
    return f


def _expected_from_get(f, keys):
    """get-many's stdout as one `get` run per key defines it (D1)."""
    out = b""
    for k in keys:
        r = _run("get", str(f), k)
        if r.returncode == 0:
            assert r.stdout.endswith(b"\n"), (k, r.stdout)
            out += b"0\t" + k.encode("utf-8") + b"\t" + r.stdout[:-1] + b"\n"
        elif r.returncode == 1:
            out += b"1\t" + k.encode("utf-8") + b"\t\n"
        else:
            raise AssertionError(f"get {k!r} exited {r.returncode}: {r.stderr!r}")
    return out


_FIXTURE = """\
s = "plain"
empty = ""
i = 42
b = true
arr = ["a", "b"]
f = 1.5
dt = 1979-05-27T07:32:00Z
uni = "ünï ß"
bs = 'C:\\src\\bs'

[tbl]
x = 1

[project.p.paths]
deep = "/d"
"""


def test_records_equal_get_per_key():
    keys = ["s", "empty", "i", "b", "arr", "f", "dt", "uni", "bs", "tbl", "absent",
            "project.nope.paths.x", "project.p.paths.deep", "s"]
    with tempfile.TemporaryDirectory() as d:
        f = _write(d, _FIXTURE)
        want = _expected_from_get(f, keys)
        r = _run("get-many", str(f), *keys)
        assert r.returncode == 0, r.stderr
        assert r.stdout == want, (r.stdout, want)
        # the fixture exercises both record kinds: 11 values, then the table,
        # the absent key and the key under a missing table
        codes = [line[:1] for line in want.split(b"\n") if line]
        assert codes.count(b"0") == 11 and codes.count(b"1") == 3, want


def test_missing_table_keys_are_1_records_rc0():
    # the amended AC limb (#795 Q2): keys under a missing table print one `1`
    # record each, no value, rc 0
    with tempfile.TemporaryDirectory() as d:
        f = _write(d, '[project.p]\ndevdoc_dir = "/d"\n')
        r = _run("get-many", str(f), "project.nope.paths.a", "project.nope.paths.b")
        assert r.returncode == 0, r.stderr
        assert r.stdout == b"1\tproject.nope.paths.a\t\n1\tproject.nope.paths.b\t\n", r.stdout


def test_unparseable_and_missing_file_exit_like_get():
    with tempfile.TemporaryDirectory() as d:
        bad = _write(d, "x = [\n")
        missing = pathlib.Path(d) / "absent.toml"
        for f in (bad, missing):
            g = _run("get", str(f), "x")
            r = _run("get-many", str(f), "x", "y")
            assert g.returncode == 2, (f, g.returncode)
            assert r.returncode == g.returncode, (f, r.returncode, r.stderr)
            assert r.stdout == b"", (f, r.stdout)
            # get's own load message, byte for byte (an unknown-verb rc 2 is not it)
            assert r.stderr == g.stderr, (r.stderr, g.stderr)


def test_no_key_is_usage_rc2():
    with tempfile.TemporaryDirectory() as d:
        f = _write(d, 'k = "v"\n')
        r = _run("get-many", str(f))
        assert r.returncode == 2
        assert r.stdout == b""
        assert b"usage: _toml.py get-many <file> <dotted>..." in r.stderr, r.stderr


def test_unframeable_key_is_rc3_with_empty_stdout():
    with tempfile.TemporaryDirectory() as d:
        f = _write(d, 'ok = "fine"\nnl = "a\\u0000\\nb"\n')
        # a TAB/CR/LF key cannot be framed; nor can a value holding NUL beside
        # CR or LF (#1199: its E record would end at the NUL under printf %b)
        for bad in ("nl", "a\tb", "a\nb", "a\rb"):
            # a good key first: nothing is printed unless every record frames
            r = _run("get-many", str(f), "ok", bad)
            assert r.returncode == 3, (bad, r.returncode, r.stderr)
            assert r.stdout == b"", (bad, r.stdout)
            assert repr(bad).encode("utf-8") in r.stderr, (bad, r.stderr)


def test_cr_or_lf_value_is_one_escaped_E_record():
    # #1199: carried, not refused. The escape is the codec the bash readers
    # decode with printf %b: \ doubled; LF, CR, TAB as \n \r \t; other C0
    # bytes and DEL as \xHH. The expected bytes are hand-written, and get's
    # text is checked against the same value.
    with tempfile.TemporaryDirectory() as d:
        f = _write(d, 'ok = "fine"\nlf = "a\\nb\\\\"\ncr = "a\\rb\\t\\u001f\\u007f"\n')
        r = _run("get-many", str(f), "ok", "lf", "cr")
        assert r.returncode == 0, r.stderr
        assert r.stdout == b"0\tok\tfine\nE\tlf\ta\\nb\\\\\nE\tcr\ta\\rb\\t\\x1f\\x7f\n", r.stdout
        assert _run("get", str(f), "lf").stdout == b"a\nb\\\n"
        assert _run("get", str(f), "cr").stdout == b"a\rb\t\x1f\x7f\n"


def test_unprintable_value_is_1_record_while_get_exits_1():
    with tempfile.TemporaryDirectory() as d:
        f = _write(d, "k = [{a = 1}]\n")
        assert _run("get", str(f), "k").returncode == 1
        r = _run("get-many", str(f), "k")
        assert r.returncode == 0, r.stderr
        assert r.stdout == b"1\tk\t\n", r.stdout


def test_value_may_hold_tab():
    with tempfile.TemporaryDirectory() as d:
        f = _write(d, 'k = "a\\tb"\n')
        r = _run("get-many", str(f), "k")
        assert r.returncode == 0, r.stderr
        assert r.stdout == b"0\tk\ta\tb\n", r.stdout


def test_stdout_is_utf8_lf():
    with tempfile.TemporaryDirectory() as d:
        f = _write(d, 'k = "ünï"\nj = "x"\n')
        r = _run("get-many", str(f), "k", "j")
        assert r.returncode == 0, r.stderr
        assert b"\r" not in r.stdout, r.stdout
        assert r.stdout.decode("utf-8") == "0\tk\tünï\n0\tj\tx\n", r.stdout


if __name__ == "__main__":
    import traceback
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    failed = 0
    for t in tests:
        try:
            t()
            print(f"ok   {t.__name__}")
        except Exception:
            failed += 1
            print(f"FAIL {t.__name__}")
            traceback.print_exc()
    print(f"\n{len(tests) - failed}/{len(tests)} passed")
    raise SystemExit(1 if failed else 0)
