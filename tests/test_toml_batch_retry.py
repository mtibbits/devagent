"""#1046 — _toml.py's batched readers load through _load(retry=True).

A new file beside tests/test_toml_windows_retry.py (whose wiring test pins
the other lock-free readers), so that file stays unedited. Framework-agnostic
like it: pytest collects the test_* functions, and a bare
``python3 tests/test_toml_batch_retry.py`` runs them without pytest.
"""

import contextlib
import importlib.util
import io
import pathlib
import tempfile

_TOML_PATH = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "lib" / "_toml.py"
_spec = importlib.util.spec_from_file_location("_toml_batch_under_test", _TOML_PATH)
toml = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(toml)


@contextlib.contextmanager
def _spy_load():
    seen = []
    real_load = toml._load

    def spy(path, retry=False):
        seen.append((pathlib.Path(path).name, retry))
        return real_load(path, retry=retry)

    toml._load = spy
    try:
        yield seen
    finally:
        toml._load = real_load


def test_list_keys_many_loads_each_file_once_with_retry():
    with _spy_load() as seen, tempfile.TemporaryDirectory() as d, \
            contextlib.redirect_stdout(io.StringIO()) as out:
        a = pathlib.Path(d) / "a.toml"
        b = pathlib.Path(d) / "b.toml"
        a.write_text('[t]\nk = 1\n[u]\nv = 2\n')
        b.write_text('[parked]\nIssue-1 = true\n')
        rc = toml.main(["list-keys-many", str(a), "t", "u", "--file", str(b), "parked",
                        "--file", str(a), "t"])
        assert rc == 0, rc
        assert seen == [("a.toml", True), ("b.toml", True)], \
            f"list-keys-many must _load(retry=True) once per distinct file; saw {seen}"
        assert out.getvalue() == "0\tk\n0\tv\n0\tIssue-1\n0\tk\n", repr(out.getvalue())


def test_get_each_several_keys_loads_once_with_retry():
    with _spy_load() as seen, tempfile.TemporaryDirectory() as d, \
            contextlib.redirect_stdout(io.StringIO()):
        f = pathlib.Path(d) / "c.toml"
        f.write_text('[project.a]\nsource_dir = "/a"\n')
        rc = toml.main(["get-each", str(f), "project", "source_dir", "devdoc_dir", "worktree_root"])
        assert rc == 0, rc
        assert seen == [("c.toml", True)], f"get-each must _load(retry=True) once; saw {seen}"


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
    raise SystemExit(1 if failed else 0)
