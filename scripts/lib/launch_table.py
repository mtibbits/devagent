#!/usr/bin/env python3
"""Draw the /devagent:launch table from the per-machine query results (#1152).

    launch_table.py render <dir> <query_secs> [<now_ms>]

<dir> holds hosts.tsv (hosts.py's stdout) and, for the H record at index i
(0-based, counting every H line) whose mode is local or ssh, <i>.out, <i>.err
and <i>.rc. Exits 0 (the table on stdout) or 2 (bad argv); 1 is a crash.

The decisions (rows D1, cells D2, layout D4) are in imPlan Task 3; D3, the
control-character class, lives in hosts.py's sanitize().
"""

import importlib.util
import json
import math
import os
import re
import sys
import time

USAGE = "usage: launch_table.py render <dir> <query_secs> [<now_ms>]"

_spec = importlib.util.spec_from_file_location(
    "_launch_hosts", os.path.join(os.path.dirname(os.path.abspath(__file__)), "hosts.py"))
_hosts = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_hosts)
sanitize = _hosts.sanitize

COLUMNS = ("HOST", "KIND", "STATE", "NAME", "FOLDER", "AGE", "ID")
KINDS = ("interactive", "background")
HIDDEN_STATES = ("done", "stopped")
FLAG_STATES = ("blocked", "failed")
# An id reaches a printed command line only when it matches this: never a
# leading '-', so a pasted line cannot carry an option.
ID_RE = r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}"
NO_ID = "(id not shown: unexpected characters)"
HOUR_NOTE = ("Claude Code stops an idle background session after about an hour; the "
             "session still waits for you, and claude attach <id> resumes it.")
NO_OTHERS = ("launch: no other machines are configured; add [hosts.<name>] tables to "
             "config.toml (see docs/configuration.md, \"Hosts\")")


def _finite_number(x):
    """x as a finite float, or None. Never raises (bool, 10**400 and NaN included)."""
    if isinstance(x, bool) or not isinstance(x, (int, float)):
        return None
    try:
        value = float(x)
    except (OverflowError, ValueError):
        return None
    return value if math.isfinite(value) else None


def _str(x):
    return x if isinstance(x, str) else None


def age(started, now_ms):
    start = _finite_number(started)
    if start is None:
        return "?"
    seconds = int(max(0.0, now_ms - start) // 1000)
    if seconds < 60:
        return "%ds" % seconds
    if seconds < 3600:
        return "%dm" % (seconds // 60)
    if seconds < 48 * 3600:
        return "%dh%02dm" % (seconds // 3600, seconds % 3600 // 60)
    return "%dd%02dh" % (seconds // 86400, seconds % 86400 // 3600)


def folder(cwd):
    stripped = cwd.rstrip("/\\")
    if not stripped:
        return cwd
    return re.split(r"[/\\]", stripped)[-1]


def flagged(rec):
    return rec.get("kind") == "background" and rec.get("state") in FLAG_STATES


def _no_process(rec):
    return (rec.get("kind") == "background" and rec.get("state") == "blocked"
            and rec.get("pid") is None)


def cell_state(rec):
    state = _str(rec.get("state"))
    if state is None:
        state = _str(rec.get("status"))
    if state is None:
        state = "?"
    elif _no_process(rec):
        state = "blocked (no process)"
    waiting = _str(rec.get("waitingFor"))
    if waiting is not None:
        state += ": " + waiting
    return state


def _cells(host, rec, now_ms):
    kind = rec.get("kind") if rec.get("kind") in KINDS else "?"
    name = _str(rec.get("name"))
    cwd = _str(rec.get("cwd"))
    if kind == "background":
        id_ = _str(rec.get("id"))
        id_ = "?" if id_ is None else id_
    else:
        id_ = ""
    cells = (host, kind, cell_state(rec), "?" if name is None else name,
             "?" if cwd is None else folder(cwd), age(rec.get("startedAt"), now_ms), id_)
    return [sanitize(c) for c in cells]


def _last_line(err):
    lines = [l.rstrip("\r") for l in err.decode("utf-8", errors="replace").split("\n")]
    lines = [l for l in lines if l.strip()]
    return sanitize(lines[-1]) if lines else "(no message)"


def records(result):
    """(records, note) for one machine's (rc, out, err); result is None when the
    .rc is missing. (None, None) means the bound cut the query off (rc 124/137)."""
    if result is None:
        return None, "unreadable output"
    rc, out, err = result
    if rc in (124, 137):
        return None, None  # caller words the timeout (it knows query_secs)
    if rc != 0:
        return None, ("exit %d: %s" % (rc, _last_line(err)))
    try:
        data = json.loads(out.decode("utf-8", errors="replace"))
    except Exception:
        return None, "unreadable output"
    if not isinstance(data, list) or not all(isinstance(r, dict) for r in data):
        return None, "unreadable output"
    return [r for r in data if r.get("state") not in HIDDEN_STATES], None


def _sort_key(item):
    machine, rec = item
    start = _finite_number(rec.get("startedAt"))
    return (0 if flagged(rec) else 1, machine, (0, start) if start is not None else (1, 0.0))


def _command(verb, sub, id_, host, mode, dest):
    if not isinstance(id_, str):
        return None
    if not re.fullmatch(ID_RE, id_):
        return "to %s a session on %s: %s" % (verb, sanitize(host), NO_ID)
    if mode == "local":
        return "to %s %s on %s: claude %s %s" % (verb, id_, host, sub, id_)
    return "to %s %s on %s: ssh %s, then claude %s %s" % (verb, id_, host, dest, sub, id_)


def render(hosts, results, now_ms, query_secs):
    """hosts: [(name, mode, dest or None)], this machine first. results: one entry
    per host, (rc, out_bytes, err_bytes) or None (mode none, or a missing .rc)."""
    rows = []
    notes = []
    for i, (name, mode, dest) in enumerate(hosts):
        if mode == "none":
            notes.append("%s: not reachable from here (its [hosts] entry has no ssh)" % name)
            continue
        result = results[i]
        recs, note = records(result)
        if recs is None and note is None:
            notes.append("%s: no answer within %s s" % (name, query_secs))
        elif recs is None:
            if note.startswith("exit "):
                note = ("ssh " if mode == "ssh" else "claude ") + note
            notes.append("%s: %s" % (name, note))
        elif not recs:
            notes.append("%s: no sessions" % name)
        else:
            rows.extend((i, rec) for rec in recs)
    rows.sort(key=_sort_key)

    table = [list(COLUMNS)] + [_cells(hosts[i][0], rec, now_ms) for i, rec in rows]
    widths = [max(len(r[c]) for r in table) for c in range(len(COLUMNS))]
    marks = ["  "] + ["! " if flagged(rec) else "  " for _, rec in rows]
    lines = []
    for mark, cells in zip(marks, table):
        lines.append((mark + "  ".join(c.ljust(w) for c, w in zip(cells, widths))).rstrip())

    resumed = False
    for i, rec in rows:
        if not flagged(rec):
            continue
        name, mode, dest = hosts[i]
        if _no_process(rec):
            line = _command("resume", "attach", rec.get("id"), name, mode, dest)
            resumed = resumed or (line is not None and NO_ID not in line)
        elif rec.get("state") == "failed":
            line = _command("remove", "rm", rec.get("id"), name, mode, dest)
        else:
            line = None
        if line is not None:
            lines.append(line)
    if resumed:
        lines.append(HOUR_NOTE)
    lines.extend(notes)
    if len(hosts) == 1:
        lines.append(NO_OTHERS)
    return "".join(l + "\n" for l in lines)


def _read(path):
    try:
        with open(path, "rb") as fh:
            return fh.read()
    except OSError:
        return None


def _load_dir(d):
    hosts = []
    with open(os.path.join(d, "hosts.tsv"), "rb") as fh:
        for line in fh.read().decode("utf-8").split("\n"):
            parts = line.split("\t")
            if parts[0] == "H" and len(parts) == 4:
                hosts.append((parts[1], parts[2], None if parts[3] == "-" else parts[3]))
    results = []
    for i, (_, mode, _) in enumerate(hosts):
        if mode == "none":
            results.append(None)
            continue
        rc_text = _read(os.path.join(d, "%d.rc" % i))
        try:
            rc = int(rc_text.decode("ascii").strip())
        except (AttributeError, UnicodeDecodeError, ValueError):
            results.append(None)
            continue
        results.append((rc, _read(os.path.join(d, "%d.out" % i)) or b"",
                        _read(os.path.join(d, "%d.err" % i)) or b""))
    return hosts, results


def main(argv):
    # Copied from _toml.py main(): UTF-8 and no newline translation on both streams
    # (#294), keeping each stream's errors handler; identity on POSIX.
    for _s in (sys.stdout, sys.stderr):
        try:
            _s.reconfigure(newline="", encoding="utf-8", errors=_s.errors)
        except (AttributeError, ValueError, OSError):
            pass
    if (len(argv) not in (3, 4) or argv[0] != "render"
            or not all(re.fullmatch(r"[0-9]{1,15}", a) for a in argv[2:])):
        print(USAGE, file=sys.stderr)
        return 2
    now_ms = int(argv[3]) if len(argv) == 4 else int(time.time() * 1000)
    hosts, results = _load_dir(argv[1])
    sys.stdout.write(render(hosts, results, now_ms, int(argv[2])))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
