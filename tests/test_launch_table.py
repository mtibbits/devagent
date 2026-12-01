"""Tests for scripts/lib/launch_table.py (#1152): the /devagent:launch table.

render() is called directly with literal records; the CLI legs write the files
launch.sh writes (hosts.tsv, <i>.out/.err/.rc) and run from the parent directory
with a relative path. Every expected line is a literal.
"""
import importlib.util
import json
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
TABLE = REPO / "scripts" / "lib" / "launch_table.py"

NOW = 1_000_000_000_000  # ms
HOUR_NOTE = ("Claude Code stops an idle background session after about an hour; the "
             "session still waits for you, and claude attach <id> resumes it.")
NO_OTHERS = ("launch: no other machines are configured; add [hosts.<name>] tables to "
             "config.toml (see docs/configuration.md, \"Hosts\")")
HEADER = "HOST  KIND  STATE  NAME  FOLDER  AGE  ID"


def _module():
    spec = importlib.util.spec_from_file_location("launch_table_under_test", TABLE)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


LT = _module()


def ago(seconds):
    return NOW - seconds * 1000


def ok(*records):
    return (0, json.dumps(list(records)).encode("utf-8"), b"")


def bg(id_, state, name="n", cwd="/w/p", age=60, **extra):
    r = {"kind": "background", "id": id_, "state": state, "name": name, "cwd": cwd,
         "startedAt": ago(age)}
    r.update(extra)
    return r


def ia(status="busy", name="n", cwd="/w/p", age=60, **extra):
    r = {"kind": "interactive", "status": status, "name": name, "cwd": cwd,
         "startedAt": ago(age), "pid": 7}
    r.update(extra)
    return r


LAP = [("lap", "local", None)]


def render(hosts, results, secs=20):
    return LT.render(hosts, results, NOW, secs)


def rows(text):
    """The table rows (header excluded), each as its list of cells."""
    lines = text.splitlines()
    out = []
    for line in lines[1:]:
        if not line.startswith(("! ", "  ")):
            break
        out.append(line)
    return out


def after(text):
    """Every line after the table."""
    lines = text.splitlines()
    return lines[1 + len(rows(text)):]


# --- golden -------------------------------------------------------------------

GOLDEN = """\
  HOST  KIND         STATE                  NAME   FOLDER    AGE    ID
! lap   background   failed                 build  proj      3d01h  b3
! lap   background   blocked: input needed  plan   proj      12m    b2
! nuc   background   blocked (no process)   fix    devAgent  2h05m  b1
  lap   interactive  busy                   ?      gantry    45s
  desk  background   working                spike  volk      1h00m  b4
to remove b3 on lap: claude rm b3
to resume b1 on nuc: ssh nuc, then claude attach b1
Claude Code stops an idle background session after about an hour; the session still waits for you, and claude attach <id> resumes it.
desk2: ssh exit 255: ssh: connect to host desk2 port 22: Connection refused
"""


def _golden_inputs():
    hosts = [("lap", "local", None), ("nuc", "ssh", "nuc"), ("desk", "ssh", "desk"),
             ("desk2", "ssh", "desk2")]
    lap_ia = ia(status="busy", cwd="/home/u/gantry", age=45)
    del lap_ia["name"]
    results = [
        ok(lap_ia,
           bg("b2", "blocked", name="plan", cwd="/home/u/proj", age=720, pid=11,
              waitingFor="input needed"),
           bg("b3", "failed", name="build", cwd="C:\\Users\\u\\proj\\", age=262800)),
        ok(bg("b1", "blocked", name="fix", cwd="/home/u/src/devAgent", age=7500),
           bg("b0", "done", name="old", age=99)),
        ok(bg("b4", "working", name="spike", cwd="/home/u/volk", age=3600, pid=12)),
        (255, b"", b"ssh: connect to host desk2 port 22: Connection refused\r\n"),
    ]
    return hosts, results


def test_golden_three_machines():
    hosts, results = _golden_inputs()
    assert render(hosts, results) == GOLDEN


# --- flags and states ---------------------------------------------------------

def test_blocked_without_pid():
    text = render([("lap", "local", None), ("nuc", "ssh", "me@nuc")],
                  [ok(), ok(bg("b1", "blocked"))])
    assert rows(text)[0].startswith("! nuc   background  blocked (no process)")
    assert after(text)[:2] == ["to resume b1 on nuc: ssh me@nuc, then claude attach b1",
                               HOUR_NOTE]


def test_blocked_with_null_pid_is_no_process():
    text = render(LAP, [ok(bg("b1", "blocked", pid=None))])
    assert "blocked (no process)" in rows(text)[0]
    assert "to resume b1 on lap: claude attach b1" in after(text)


def test_blocked_with_pid_not_no_process():
    text = render(LAP, [ok(bg("b1", "blocked", pid=5))])
    assert rows(text)[0].startswith("! lap   background  blocked")
    assert "no process" not in text
    assert not any(l.startswith("to resume") for l in after(text))
    assert HOUR_NOTE not in text


def test_failed_without_pid_listed_and_flagged():
    text = render(LAP, [ok(bg("b9", "failed"))])
    assert rows(text)[0].startswith("! lap   background  failed")
    assert after(text)[0] == "to remove b9 on lap: claude rm b9"
    assert HOUR_NOTE not in text


def test_remote_remove_line():
    text = render([("lap", "local", None), ("nuc", "ssh", "nuc")],
                  [ok(), ok(bg("b9", "failed"))])
    assert "to remove b9 on nuc: ssh nuc, then claude rm b9" in after(text)


def test_waitingFor_appended():
    text = render(LAP, [ok(bg("b1", "working", pid=3, waitingFor="approve edit"))])
    assert "working: approve edit" in rows(text)[0]


def test_waitingFor_not_a_string_ignored():
    text = render(LAP, [ok(bg("b1", "working", pid=3, waitingFor=3))])
    assert rows(text)[0][2:].split()[2] == "working"
    assert ":" not in rows(text)[0]


def test_done_and_stopped_hidden():
    text = render(LAP, [ok(bg("b1", "done"), bg("b2", "stopped"), bg("b3", "working"))])
    assert len(rows(text)) == 1
    assert "b3" in rows(text)[0]


def test_interactive_never_flagged():
    text = render(LAP, [ok(ia(status="waiting", waitingFor="permission", state="blocked"))])
    assert rows(text)[0].startswith("  lap")


def test_flagged_first_then_machine_then_age():
    hosts = [("lap", "local", None), ("nuc", "ssh", "nuc")]
    results = [
        ok(ia(name="i-new", age=10), ia(name="i-old", age=500),
           bg("f1", "failed", name="f-lap", age=5)),
        ok(bg("f2", "blocked", name="f-nuc", age=9000, pid=1), ia(name="n-ia", age=1),
           ia(name="n-unknown-age", startedAt=None), ia(name="n-old", age=999)),
    ]
    names = [r[2:].split()[3] for r in rows(render(hosts, results))]
    assert names == ["f-lap", "f-nuc", "i-old", "i-new", "n-old", "n-ia", "n-unknown-age"]


def test_hour_note_once():
    text = render(LAP, [ok(bg("b1", "blocked"), bg("b2", "blocked"))])
    assert text.count(HOUR_NOTE) == 1
    assert after(text) == ["to resume b1 on lap: claude attach b1",
                           "to resume b2 on lap: claude attach b2", HOUR_NOTE, NO_OTHERS]
    assert HOUR_NOTE not in render(LAP, [ok(bg("b1", "failed"), ia())])


def test_command_lines_need_a_plain_id():
    text = render(LAP, [ok(bg("b;rm -rf ~", "blocked"), bg("x y", "failed"),
                           bg(None, "blocked", age=1))])
    assert after(text) == [
        "to resume a session on lap: (id not shown: unexpected characters)",
        "to remove a session on lap: (id not shown: unexpected characters)",
        NO_OTHERS,
    ]


def test_dash_led_id_never_reaches_a_command():
    text = render(LAP, [ok(bg("--all", "failed"), bg("-h", "blocked"))])
    assert "claude rm --all" not in text
    assert "claude attach -h" not in text
    assert after(text)[:2] == [
        "to remove a session on lap: (id not shown: unexpected characters)",
        "to resume a session on lap: (id not shown: unexpected characters)",
    ]


def test_lone_surrogate_is_replaced():
    rec = bg("b1", "working", name="\ud83d trunc", pid=1, waitingFor="x\udc00")
    text = render(LAP, [ok(rec)])
    assert "? trunc" in text and "working: x?" in text
    text.encode("utf-8")  # no lone surrogate survives


def test_render_cli_lone_surrogate_prints(tmp_path):
    out = b'[{"kind":"interactive","status":"busy","name":"\\ud83d trunc","cwd":"/w/p","startedAt":0}]'
    _write_dir(tmp_path / "draw", "P\t\nH\tlap\tlocal\t-\n", {"0.out": out, "0.rc": b"0\n"})
    proc = subprocess.run([sys.executable, str(TABLE), "render", "draw", "20", str(NOW)],
                          cwd=str(tmp_path), capture_output=True)
    assert proc.returncode == 0, proc.stderr
    assert "? trunc" in proc.stdout.decode("utf-8")


def test_id_class_bounds():
    assert "claude attach " + "a" * 128 in render(LAP, [ok(bg("a" * 128, "blocked"))])
    assert "(id not shown" in render(LAP, [ok(bg("a" * 129, "blocked"))])
    assert "claude attach A.b_c-9" in render(LAP, [ok(bg("A.b_c-9", "blocked"))])


# --- cells --------------------------------------------------------------------

def test_missing_fields_show_question_mark():
    for bad in (None, 3, ["x"]):
        rec = {"kind": bad, "state": bad, "status": bad, "name": bad, "cwd": bad,
               "startedAt": bad if isinstance(bad, list) else "x"}
        cells = rows(render(LAP, [ok(rec)]))[0].split()
        assert cells == ["lap", "?", "?", "?", "?", "?"]  # ID blank: not background
    rec = {"kind": "background"}
    cells = rows(render(LAP, [ok(rec)]))[0].split()
    assert cells == ["lap", "background", "?", "?", "?", "?", "?"]
    rec = {"kind": "background", "id": 7, "state": "working"}
    assert rows(render(LAP, [ok(rec)]))[0].split()[-1] == "?"


def test_unknown_kind_shows_question_mark():
    cells = rows(render(LAP, [ok(ia(kind="remote"))]))[0].split()
    assert cells[1] == "?"


def test_background_without_id_or_state():
    rec = {"kind": "background", "status": "busy", "pid": 4, "name": "bgjob",
           "cwd": "/w/p", "startedAt": ago(5)}
    row = rows(render(LAP, [ok(rec)]))[0]
    assert row.startswith("  lap")
    assert row.split() == ["lap", "background", "busy", "bgjob", "p", "5s", "?"]


@pytest.mark.parametrize("cwd,want", [
    ("C:\\Users\\u\\proj\\", "proj"), ("C:\\", "C:"), ("/", "/"), ("/home/u/proj/", "proj"),
    ("/home/u/proj", "proj"), ("proj", "proj"), ("C:/a/b", "b"), ("\\\\", "\\\\"),
])
def test_folder(cwd, want):
    assert LT.folder(cwd) == want


@pytest.mark.parametrize("seconds,want", [
    (0, "0s"), (59, "59s"), (60, "1m"), (59 * 60, "59m"), (3600, "1h00m"),
    (47 * 3600 + 59 * 60, "47h59m"), (48 * 3600, "2d00h"), (3 * 86400 + 3600, "3d01h"),
])
def test_age(seconds, want):
    assert LT.age(ago(seconds), NOW) == want


@pytest.mark.parametrize("started", [None, True, False, "x", float("inf"), float("-inf"),
                                     float("nan"), 10 ** 400, -10 ** 400, [1]])
def test_age_unknown(started):
    assert LT.age(started, NOW) == "?"


def test_age_future_start_is_zero():
    assert LT.age(NOW + 5000, NOW) == "0s"
    assert LT.age(float(ago(90)), NOW) == "1m"


def test_huge_start_sorts_last_without_raising():
    text = render(LAP, [ok(ia(name="huge", startedAt=10 ** 400), ia(name="fine", age=3))])
    assert [r[2:].split()[3] for r in rows(text)] == ["fine", "huge"]


def test_control_chars_replaced():
    nasty = "a\x1b[2Jb\x00c\x7fd\x9be\u202ef\tg\nh\u00e9"
    shown = "a?[2Jb?c?d?e?f?g?h\u00e9"
    rec = bg("b1", "working", name=nasty, cwd="/w/" + nasty, pid=1, waitingFor=nasty)
    line = "a\x1b[2Jb\x00c\x7fd\x9be\u202ef\tg\u00e9"  # one line: no LF or CR
    text = render([("lap", "local", None), ("nuc", "ssh", "nuc")],
                  [ok(rec), (255, b"", ("first\n" + line + "\r\n").encode("utf-8"))])
    cells = rows(text)[0]
    assert ("working: " + shown) in cells
    assert cells.count(shown) == 3
    assert "nuc: ssh exit 255: a?[2Jb?c?d?e?f?g\u00e9" in text
    for ch in "\x1b\x00\x7f\x9b\u202e\t":
        assert ch not in text


# --- machine notes ------------------------------------------------------------

def _note(mode, result, secs=20):
    hosts = [("lap", "local", None), ("m", mode, "m" if mode == "ssh" else None)]
    if mode == "local":
        hosts = [("m", "local", None), ("x", "none", None)]
        text = render(hosts, [result, None], secs)
    else:
        text = render(hosts, [ok(), result], secs)
    return [l for l in after(text) if l.startswith("m: ")]


def test_notes():
    assert _note("none", None) == ["m: not reachable from here (its [hosts] entry has no ssh)"]
    assert _note("ssh", (255, b"", b"warning: x\r\nPermission denied (publickey).\r\n\r\n")) \
        == ["m: ssh exit 255: Permission denied (publickey)."]
    assert _note("ssh", (1, b"", b"")) == ["m: ssh exit 1: (no message)"]
    assert _note("local", (1, b"", b"boom\n")) == ["m: claude exit 1: boom"]
    assert _note("ssh", (124, b"", b"x")) == ["m: no answer within 20 s"]
    assert _note("ssh", (137, b"", b""), secs=7) == ["m: no answer within 7 s"]
    for out in (b"not json", b"{}", b"[1]", b"", b"\xff\xfe"):
        assert _note("ssh", (0, out, b"")) == ["m: unreadable output"], out
    assert _note("ssh", None) == ["m: unreadable output"]
    assert _note("ssh", (2, json.dumps([ia()]).encode(), b"")) == ["m: ssh exit 2: (no message)"]


def test_no_sessions():
    text = render([("lap", "local", None), ("nuc", "ssh", "nuc")],
                  [ok(bg("b1", "done")), ok()])
    assert text == "  " + HEADER + "\nlap: no sessions\nnuc: no sessions\n"


def test_no_others_line():
    assert render(LAP, [ok(ia())]).splitlines()[-1] == NO_OTHERS
    text = render([("lap", "local", None), ("x", "none", None)], [ok(ia()), None])
    assert NO_OTHERS not in text


def test_header_always_printed():
    assert render(LAP, [ok()]).splitlines()[0] == "  " + HEADER


# --- CLI ----------------------------------------------------------------------

def _write_dir(d, hosts_tsv, files):
    d.mkdir()
    (d / "hosts.tsv").write_bytes(hosts_tsv.encode("utf-8"))
    for name, data in files.items():
        (d / name).write_bytes(data)


def test_render_cli_relative_dir(tmp_path):
    hosts_tsv = "P\t\nH\tlap\tlocal\t-\nH\twin\tnone\t-\nH\tnuc\tssh\tnuc\n"
    _write_dir(tmp_path / "draw", hosts_tsv, {
        "0.out": json.dumps([bg("b1", "blocked", name="caf\u0142")]).encode(),
        "0.err": b"", "0.rc": b"0\n",
        "2.out": b"", "2.err": b"ssh: oops\n", "2.rc": b"255\n",
    })
    proc = subprocess.run([sys.executable, str(TABLE), "render", "draw", "20", str(NOW)],
                          cwd=str(tmp_path), capture_output=True,
                          env={"PATH": "/usr/bin:/bin", "PYTHONIOENCODING": "cp1252"})
    assert proc.returncode == 0, proc.stderr
    assert proc.stderr == b""
    text = proc.stdout.decode("utf-8")
    assert b"\r" not in proc.stdout
    assert rows(text)[0].split()[:4] == ["!", "lap", "background", "blocked"]
    assert "caf\u0142" in text
    assert after(text) == ["to resume b1 on lap: claude attach b1", HOUR_NOTE,
                           "win: not reachable from here (its [hosts] entry has no ssh)",
                           "nuc: ssh exit 255: ssh: oops"]


def test_render_cli_missing_rc_is_unreadable(tmp_path):
    _write_dir(tmp_path / "draw", "P\t\nH\tlap\tlocal\t-\n", {"0.out": b"[]"})
    proc = subprocess.run([sys.executable, str(TABLE), "render", "draw", "20", str(NOW)],
                          cwd=str(tmp_path), capture_output=True)
    assert proc.returncode == 0
    assert proc.stdout.decode().splitlines()[1:] == ["lap: unreadable output", NO_OTHERS]


@pytest.mark.parametrize("argv", [[], ["render"], ["render", "d"], ["render", "d", "x"],
                                  ["render", "d", "20", "y"], ["bogus", "d", "20"],
                                  ["render", "d", "20", "1", "2"]])
def test_render_cli_bad_argv(tmp_path, argv):
    proc = subprocess.run([sys.executable, str(TABLE)] + argv, cwd=str(tmp_path),
                          capture_output=True)
    assert proc.returncode == 2
    assert proc.stdout == b""
