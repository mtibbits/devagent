#!/usr/bin/env python3
"""The rules of devdoc-commit-target.sh (#1388): items, holds, records and the result.

    judge <run dir> <repo dir>          the items of one repository and their holds
    names <run dir> <repo dir>...       the given names that match no item (4: a held one)
    held <run dir> <repo dir>           the record of every held item there
    show <run dir> <repo dir> <i> <state> [<why>]     one item's record (a text on stdin)
    note <run dir> <why>                one note record (name, NUL, text on stdin)
    end <run dir> <list|commit>         the end record; exits with the result's status

The run directory holds `items` and `holds` (the caller's names) and `log`, a copy of
every record printed here. A repo directory holds, from the script, `repo` (key=value),
`projects` (devdoc_dir, name, why, text), `status`, `errors` and `files` (git's output),
and, from judge, `names`, `verdicts`, `due`, `held`, `unseen` and per item `scope.<i>`,
`specs.<i>`, `path.<i>`, `subject.<i>`, `units.<i>` and `tracked.<i>`. Lists are
NUL-terminated bytes, because a path may hold anything else and Windows rewrites
arguments. judge runs with the repository's top as its working directory, a folder other
sessions write to, so every start is `python3 -I`. Python 3.8 or later, stdlib only.
"""
import importlib.util
import json
import os
import re
import stat
import sys
import time

# By path: under -I this folder is not on the import path.
_spec = importlib.util.spec_from_file_location(
    "_devdoc_hosts", os.path.join(os.path.dirname(os.path.abspath(__file__)), "hosts.py"))
_hosts = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_hosts)
sanitize = _hosts.sanitize

VERSION = 1
RESULT = {"done": 0, "incomplete": 3, "failed": 1}
LARGE = 10 * 1024 * 1024
BLOCK = 1024 * 1024             # the key search reads this much at a time ...
OVERLAP = 128                   # ... and this much of the block before it again
WINDOWS = os.name == "nt" or sys.platform in ("cygwin", "msys")
RETRY = 1.0                     # seconds, for one item's first refused open, on Windows
KEY = re.compile(rb"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----")
OWN = re.compile(r"\.devagent-wbs[-.]")
# The second one is for what a lock folder holds: a glob matches whole paths only.
OWN_SPECS = [":(top,exclude,glob)**/.devagent-wbs[-.]*",
             ":(top,exclude,glob)**/.devagent-wbs[-.]*/**"]
CONFLICT = {"UU", "AA", "DD", "AU", "UA", "DU", "UD"}
WBS = ("WBS.md", "WBS-ownership.jsonl")
REGISTER = "templates/potholes.md"
# git status exits 0 and leaves these paths out of its answer.
UNREAD = re.compile(r"(?:warning: could not open directory '(.*?)/?'"
                    r"|((?!warning: |error: ).+)): [^:]+")

# Every hold: may naming the item lift it, and does it leave the run incomplete.
HOLDS = {
    "busy": (True, False), "large": (True, True), "key": (True, True),
    "deleted": (True, True), "off": (False, False), "trust": (False, True),
    "nested": (False, True), "state": (False, True), "branch": (False, True),
    "conflict": (False, True), "quarantined": (False, True),
    "unreadable": (False, True), "lock": (False, True), "failed": (False, True),
    "time": (False, True), "kept": (False, True), "unknown": (False, True),
}


def fields(path):
    with open(path, "rb") as fh:
        return fh.read().decode("utf-8", "surrogateescape").split("\0")[:-1]


def put(path, words):
    with open(path, "wb") as fh:
        fh.write("".join(w + "\0" for w in words).encode("utf-8", "surrogateescape"))


def under(path, folder):
    return folder == "." or path == folder or path.startswith(folder + "/")


def home_of(path, projects):
    """The project folder a path belongs to: the longest that holds it, or None. The top
    is "." and loses to every folder, a one-letter one included."""
    return max((r for r in projects if under(path, r)),
               key=lambda r: (r != ".", len(r)), default=None)


def group(path, projects):
    """(item, project folder or None, the files of a two-file item or None), or None."""
    path = path.rstrip("/")
    if any(OWN.match(c) for c in path.split("/")):
        return None
    home = home_of(path, projects)
    if path == home:
        return path, home, None
    pre = "" if home in (None, ".") else home + "/"
    rest = path[len(pre):]
    parts = rest.split("/")
    if rest == REGISTER:
        return path, home, None
    if home is not None and rest in WBS:
        return pre + WBS[0], home, [pre + n for n in WBS]
    if home is not None and parts[0] == "Captures" and len(parts) > 1:
        return pre + "/".join(parts[:2]), home, None
    return pre + parts[0], home, None


def holds_items(path, projects):
    """True for a folder above the items: when it cannot be read, items are missing."""
    if any(under(r, path) for r in projects) or path in ("", "templates"):
        return True
    home = home_of(path, projects)
    rest = path if home in (None, ".") else path[len(home) + 1:]
    return home is not None and rest in ("Captures", "templates")


class Walk:
    """Every file of an item, changed or not: the newest time, faults, repositories."""

    def __init__(self, now, skip):
        self.now, self.skip = now, skip
        self.newest = self.nested = self.bad = None

    def date(self, when):
        self.newest = when if self.newest is None else max(self.newest, when)

    def see(self, path):
        try:
            st = os.lstat(path)
            if stat.S_ISDIR(st.st_mode):
                self.folder(path)
                return
            self.date(st.st_mtime)
            if stat.S_ISREG(st.st_mode) and not os.access(path, os.R_OK):
                self.bad = self.bad or path
        except FileNotFoundError:
            self.date(self.now)     # it went away during the walk: somebody is at work
        except OSError:
            self.bad = self.bad or path

    def folder(self, path):
        for name in sorted(os.listdir(path)):
            if name == ".git":
                self.nested = self.nested or path
            elif path + "/" + name not in self.skip and not OWN.match(name):
                self.see(path + "/" + name)


def ago(seconds):
    if seconds < 0:
        return "changed at a time in the future"
    minutes = int(seconds // 60)
    if minutes < 120:
        return "changed %d min ago" % minutes
    return "changed %d h ago" % (minutes // 60)


def open_shared(path, patient):
    """open() for a file another session may be replacing: Windows refuses a reader for a
    moment then. Not patient after an item's first failure, so the wait has a bound."""
    end = time.monotonic() + RETRY
    while True:
        try:
            return open(path, "rb")
        except PermissionError:
            if not (WINDOWS and patient) or time.monotonic() >= end:
                raise
            time.sleep(0.02)


def has_key(fh, size):
    """Read in blocks and never mapped: another session may cut the file short."""
    tail = b""
    for _ in range(size // BLOCK + 1):
        data = tail + fh.read(BLOCK)
        if KEY.search(data):
            return True
        tail = data[-OVERLAP:]
    return False


def content_holds(path, walk):
    """The size and key holds of one changed file."""
    out = []
    if not os.path.isfile(path) or os.path.islink(path):
        return out
    try:
        with open_shared(path, walk.bad is None) as fh:
            size = os.fstat(fh.fileno()).st_size
            if size > LARGE:
                out.append(("large", "%s is %.1f MB (over 10 MB)"
                            % (path, size / 1048576)))
            if has_key(fh, size):
                out.append(("key", "%s holds a private key block" % path))
    except FileNotFoundError:
        walk.date(walk.now)
    except OSError:
        walk.bad = walk.bad or path
    return out


def quarantined(item, home):
    """quarantine_marked (quarantine.sh), for an item: change them together."""
    marks = [item]
    if home is None and os.path.isdir(item):    # a folder of no project here: its issues
        marks += [item + "/" + n for n in os.listdir(item)]
    return any(os.path.lexists(m + "/QUARANTINE") for m in marks)


def judge_item(item, home, files, changed, unread, repo, projects, tracked, now):
    """(age or None, holds) of one item. changed: (XY, path) pairs."""
    skip = skipped(item, home, projects)
    walk = Walk(now, skip)
    for path in files or [item]:
        if os.path.lexists(path):
            walk.see(path)
    for path in [p for _, p in changed if not os.path.lexists(p)]:
        while path and not os.path.isdir(path):
            path = os.path.dirname(path)
        walk.date(os.stat(path or ".").st_mtime)
    content = [h for _, path in changed for h in content_holds(path, walk)]
    age = None if walk.newest is None else now - walk.newest
    holds = []
    if age is not None and age < int(repo["quiet"]) * 60:
        holds.append(("busy", ago(age)))
    holds += content
    if any("D" in xy for xy, _ in changed) and not any(
            os.path.lexists(f) for f in tracked
            if (f in files if files else under(f, item))):
        holds.append(("deleted", "all its tracked files were deleted"))
    if home is not None:
        holds += [(why, text) for _, why, text in projects[home] if why]
    elif repo["loose"]:         # no project there may commit, so nothing there may be
        holds.append((repo["loose"], repo["loosetext"]))
    holds += [(why, repo[why]) for why in ("state", "branch") if repo[why]]
    if walk.nested:
        holds.append(("nested", "%s is another git repository" % walk.nested))
    holds += [("conflict", "%s has an unresolved conflict" % p)
              for xy, p in changed if xy in CONFLICT]
    bad = walk.bad or unread
    if bad:
        holds.append(("unreadable", "cannot read %s" % bad))
    elif quarantined(item, home):
        holds.append(("quarantined", "the issue is quarantined"))
    return None if age is None else int(age), holds


def skipped(item, home, projects):
    """What a folder item leaves to other items."""
    skip = {p for p in projects if p != home and under(p, item)}
    pre = "" if home in (None, ".") else home + "/"
    return skip | {pre + REGISTER} if item == pre + "templates" else skip


def judge(run, d, now):
    repo = dict(f.split("=", 1) for f in fields(d + "/repo"))
    projects, rows = {}, fields(d + "/projects")
    for i in range(0, len(rows), 4):
        projects.setdefault(rows[i], []).append(rows[i + 1:i + 4])
    named, kept = set(fields(run + "/items")), set(fields(run + "/holds"))
    items, unseen = {}, []
    for entry in fields(d + "/status"):
        got = group(entry[3:], projects)
        if got:
            row = items.setdefault(got[0], (got, [], []))
            row[1].append((entry[:2], entry[3:].rstrip("/")))
    with open(d + "/errors", "rb") as fh:
        errors = fh.read().decode("utf-8", "surrogateescape").splitlines()
    for line in errors:
        hit = UNREAD.fullmatch(line)
        path = hit and (hit[1] if hit[1] is not None else hit[2])
        if not hit or holds_items(path, projects):
            unseen.append(line)
            continue
        got = group(path, projects)
        if got:
            items.setdefault(got[0], (got, [], []))[2].append(path)
    tracked = fields(d + "/files")
    out = []
    put(d + "/names", [repo["label"] + i for i in items])
    for item in sorted(items):
        (_, home, files), changed, unread = items[item]
        name = repo["label"] + item
        if (named or repo["loose"] == "off") and name not in named | kept:
            continue
        age, holds = judge_item(item, home, files, changed, (unread or [None])[0],
                                repo, projects, tracked, now)
        if name in named:
            holds = [h for h in holds if not HOLDS[h[0]][0]]
        if name in kept:
            holds.append(("kept", "the caller held it back"))
        write_specs(d, len(out), item, home, files, changed, projects)
        out.append({"name": name, "age": age, "holds": holds})
    with open(d + "/verdicts", "w", encoding="ascii") as fh:
        json.dump(out, fh)
    put(d + "/due", [str(i) for i, v in enumerate(out) if not v["holds"]])
    put(d + "/held", [str(i) for i, v in enumerate(out) if v["holds"]])
    put(d + "/unseen", unseen)      # last: the script takes it for a full verdict


def write_specs(d, i, item, home, files, changed, projects):
    """What the script needs to look at item i again and to commit it."""
    out = [":(top,exclude,literal)" + s for s in sorted(skipped(item, home, projects))]
    scope = [":(top,literal)" + f for f in files or [item]] + out + OWN_SPECS
    if files:       # git add refuses a pathspec that matches nothing
        specs = [":(top,literal)" + f for f in files if f in [p for _, p in changed]]
    else:
        specs = scope
    unit = item if home in (None, ".") else item[len(home) + 1:]
    is_dir = os.path.isdir(item)
    put("%s/scope.%d" % (d, i), scope)
    put("%s/specs.%d" % (d, i), specs)
    put("%s/path.%d" % (d, i), [p for _, p in changed[:1]])
    put("%s/subject.%d" % (d, i), ["devdoc: %s devdoc-commit" % sanitize(item)])
    put("%s/units.%d" % (d, i),
        [w for p in projects.get(home, ()) if is_dir for w in (p[0], unit + "/")])
    if not any(xy == "??" for xy, _ in changed):
        put("%s/tracked.%d" % (d, i), [])


def say(run, kind, **more):
    """Print one record and keep a copy: the end record is computed from the copies."""
    line = json.dumps(dict({"v": VERSION, "type": kind}, **more), separators=(",", ":"))
    try:
        print(line, flush=True)
    except OSError:                 # nobody can read the answer: end without a traceback
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        sys.exit(1)
    with open(run + "/log", "a", encoding="ascii", newline="\n") as fh:
        fh.write(line + "\n")


def say_item(run, name, state, age, holds, **more):
    say(run, "item", name=name, state=state, age=age,
        holds=[{"why": w, "text": sanitize(t)} for w, t in holds], **more)


def verdicts(d):
    with open(d + "/verdicts", encoding="ascii") as fh:
        return json.load(fh)


def show_held(run, d):
    for v in verdicts(d):
        if v["holds"]:
            say_item(run, v["name"], "held", v["age"], v["holds"])


def show(run, d, i, state, why=None):
    """state: committed, held (its own holds, or <why> with a text), or flight/quiet."""
    v = verdicts(d)[int(i)]
    more = {}
    if why:
        v["holds"] = v["holds"] + [(why, sys.stdin.read().strip())]
    if state in ("flight", "quiet"):
        more["flight"] = state == "flight"
        state = "held" if v["holds"] else "quiet"
    say_item(run, v["name"], state, v["age"], v["holds"], **more)


def names(run, dirs):
    known = {n for d in dirs for n in fields(d + "/names")}
    for name in fields(run + "/holds"):
        if name not in known:
            say(run, "failed", why="bad-hold", text=sanitize(
                "no changed item is named %s; nothing was committed" % name))
            return 4
    for name in dict.fromkeys(fields(run + "/items")):
        if name not in known:
            say_item(run, name, "held", None,
                     [("unknown", "no changed item has that name")])
    return 0


def result_of(records, mode):
    """The result: what is left, apart from what was never due."""
    count = 0
    left = False
    for r in records:
        if r["type"] == "note":
            left = left or r["why"] != "off"
        elif r["type"] == "item":
            count += 1
            why = {h["why"] for h in r["holds"]}
            if mode == "list":
                left = left or "time" in why
            elif "busy" not in why:
                left = left or any(HOLDS[w][1] for w in why)
    return "incomplete" if left else "done", count


def main(argv):
    sys.stdout.reconfigure(newline="\n")
    word, run, rest = argv[0], argv[1], argv[2:]
    if word == "judge":
        judge(run, rest[0], time.time())
    elif word == "names":
        return names(run, rest)
    elif word == "held":
        show_held(run, *rest)
    elif word == "show":
        show(run, *rest)
    elif word == "note":
        text = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
        name, text = text.split("\0", 1)
        say(run, "note", why=rest[0], name=name, text=sanitize(text.strip()))
    elif word == "end":
        with open(run + "/log", encoding="ascii") as fh:
            result, count = result_of(map(json.loads, fh), rest[0])
        say(run, "end", result=result, items=count)
        return RESULT[result]
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
