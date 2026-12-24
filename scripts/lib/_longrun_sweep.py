"""scripts/lib/_longrun_sweep.py — #973: end the processes a wrapped run leaves.

The one reader of the run registry and the one place that signals a run's
processes. libexec/long-run.sh writes an entry per contained run and calls
`watch` and `start`; watchdog.sh calls `fire`; doctor.sh calls `list`.

An entry is $(devagent_home)/state/watchdog/<id>/run.<run>:

    v1
    session=<id>            the directory's name
    project=<name>
    issue=<name>
    run=<run>               <start epoch>-<wrapper pid>
    token=<token>           listed in DEVAGENT_RUN_TOKEN by the run's processes
    boot=<boot id>
    wrapper_pid=<n>
    wrapper_start=<n>       field 22 of /proc/<pid>/stat
    log=<path>              one line per log file
    cmd=<command>           for people; any bytes but control characters
    run_pid=<n>             appended just before the run is exec'd
    run_start=<n>

Identity: a process is a run's only when its environment lists the run's token
AND a valid entry names that token. A PID alone never is. Start time and token
are read again just before each signal. The sweeper never signals itself or one
of its ancestors.

    _longrun_sweep.py watch <entry> [--now normal|fast]
                            [--pipeline <pid>:<start>] [opts]
    _longrun_sweep.py start <session-dir> <id> [--carried <token>]... [opts]
    _longrun_sweep.py list <watchdog-root>
    _longrun_sweep.py prunable <session-dir>...
    _longrun_sweep.py fire <session-dir> <id> <project> <issue> [opts]
    _longrun_sweep.py tokens [--look] <token>... [opts]
    On a Git Bash host start and fire, and the verbs exit and guard, are
    _longrun_wsl.py's; watch is Linux only.
    opts: --config <path>
          --grace-ms <n> --bound-ms <n> --fast-grace-ms <n> --fast-bound-ms <n>
          --test-kill-fails

watch waits for the run's process to end. --pipeline names the wrapper's job
around it: when that has ended, no process is still to be registered.

watch exits 0 (nothing was left), 3 (all of it ended), 4 (something survived)
or 5 (the run never registered its process; the entry stays). Every verb exits
2 on usage. An entry of the other host kind (host=gitbash, or none) is refused.

tokens is the part that runs inside a WSL distro (#974): this file is fed to a
python there on stdin, so it reads no entry and has no __file__. It ends the
processes that list one of 1-64 tokens (--look only names them) and prints, TAB
between fields: `scan 1 <uid>`; `proc <token> <pid> <start> <uid>
<ended|survived|seen> <comm>` for each; `done <token> <killed|gone|survived>`
for each token; `end <processes looked at>`. An answer with no `end` is no
answer. As root it looks at every user's processes. It never signals PID 1 or
one of WSL's own /init processes.
 Linux only (/proc). Runs under `python3 -I -B`; output is UTF-8
bytes whatever the locale. Python 3.8 syntax floor.
"""
from __future__ import annotations

import os
import re
import select
import signal
import sys
import time

ENTRY_MAX_BYTES = 16384
COMMAND_MAX_CODEPOINTS = 200
TOKENS_MAX = 64            # tokens: in one call
HOST = "gitbash" if os.name == "nt" else "linux"      # whose entries these are
POLL_SECS = 0.1            # watch: how often the run is looked at
TERM_POLL_SECS = 0.05      # while waiting out the grace
RESCAN_SECS = 0.25         # new carriers during the grace
KILL_POLL_SECS = 0.02      # between two scans of the kill phase
TOKENLESS_SECS = 0.5       # a run process that lists no token yet (it is in exec)
ORPHAN_SECS = 2.0          # no run process and no wrapper: give up

FILE_RE = re.compile(r"run\.([0-9]{1,12}-[0-9]{1,10})")
TOKEN_RE = re.compile(r"[A-Za-z0-9_-]{1,64}")
FIELD_RE = {
    "session": re.compile(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}"),
    "project": re.compile(r"[A-Za-z0-9_-]{1,128}"),
    "issue": re.compile(r"[A-Za-z0-9_-]{1,128}"),
    "run": re.compile(r"[0-9]{1,12}-[0-9]{1,10}"),
    "token": TOKEN_RE,
    "boot": re.compile(r"[0-9a-f-]{36}"),
    "host": re.compile(r"gitbash"),
    "wsl": re.compile(r"present|absent"),
    "wsl_distro": re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}"),
    "wrapper_pid": re.compile(r"[1-9][0-9]{0,9}"),
    "wrapper_start": re.compile(r"[0-9]{1,18}"),
    "run_pid": re.compile(r"[1-9][0-9]{0,9}"),
    "run_start": re.compile(r"[0-9]{1,18}"),
}
REQUIRED = ("session", "project", "issue", "run", "token", "boot",
            "wrapper_pid", "wrapper_start", "cmd")
DISTRO_RE = FIELD_RE["wsl_distro"]
CONTROL_RE = re.compile(rb"[\x00-\x1f\x7f]")


class Invalid(Exception):
    """An entry that breaks a rule; str() is the reason token."""


class Usage(Exception):
    pass


# ---------------------------------------------------------------- entries


class Entry:
    def __init__(self, path: str, fields: dict, logs: list):
        self.path = path
        self.session = fields["session"]
        self.project = fields["project"]
        self.issue = fields["issue"]
        self.run = fields["run"]
        self.token = fields["token"]
        self.boot = fields.get("boot", "")
        self.gitbash = "host" in fields
        self.wsl = fields.get("wsl", "absent")
        self.hint = fields.get("wsl_distro", "")
        self.wrapper = (int(fields["wrapper_pid"]), int(fields["wrapper_start"]))
        self.process = None
        if "run_pid" in fields:
            self.process = (int(fields["run_pid"]), int(fields["run_start"]))
        self.unknown = False           # there is a record of it that cannot be read
        if self.gitbash:
            found = wsl_side().process_of(path, self.run)
            self.unknown = found == "unknown"
            self.process = None if self.unknown else found
        self.cmd = fields["cmd"]
        self.logs = logs

    def wrapper_live(self) -> bool:
        if self.gitbash:
            return wsl_side().may_live(*self.wrapper)
        return boot_id() in ("", self.boot) and may_live(*self.wrapper)

    def process_live(self) -> bool:
        if self.gitbash:
            return self.unknown or (self.process is not None
                                    and wsl_side().may_live(*self.process))
        return (self.process is not None and boot_id() in ("", self.boot)
                and may_live(*self.process))

    def remove(self) -> None:
        try:
            os.unlink(self.path)
        except OSError:
            pass


def parse_entry(path: str) -> Entry:
    name = FILE_RE.fullmatch(os.path.basename(path))
    if not name:
        raise Invalid("bad-name")
    try:
        with open(path, "rb") as f:
            raw = f.read(ENTRY_MAX_BYTES + 1)
    except FileNotFoundError:
        raise
    except OSError:
        raise Invalid("unreadable") from None
    if len(raw) > ENTRY_MAX_BYTES:
        raise Invalid("too-large")
    lines = raw.split(b"\n")
    if lines[0] != b"v1":
        raise Invalid("version")
    fields: dict = {}
    logs: list = []
    for line in lines[1:]:
        if not line:
            continue
        key_raw, sep, value = line.partition(b"=")
        key = key_raw.decode("ascii", errors="replace")
        if key in ("cmd", "log"):
            if not sep or CONTROL_RE.search(value):
                raise Invalid("bad-" + key)
            text = value.decode("utf-8", errors="replace")
            if key == "log":
                logs.append(text)
                continue
        elif key in FIELD_RE:
            text = value.decode("ascii", errors="replace")
            if not FIELD_RE[key].fullmatch(text):
                raise Invalid("bad-" + key)
        else:
            continue
        if key in fields:
            raise Invalid("duplicate-key")
        fields[key] = text
    if ("gitbash" if "host" in fields else "linux") != HOST:
        raise Invalid("foreign-host")
    if "host" not in fields:           # a Linux PID has at most 7 digits
        for key in ("wrapper_pid", "run_pid"):
            if len(fields.get(key, "")) > 7:
                raise Invalid("bad-" + key)
    for key in REQUIRED:
        if key == "boot" and "host" in fields:
            key = "wsl"
        if key not in fields:
            raise Invalid("missing-" + key)
    for key, other in (("run_pid", "run_start"), ("run_start", "run_pid")):
        if key in fields and other not in fields:
            raise Invalid("missing-" + other)
    if fields["run"] != name.group(1):
        raise Invalid("bad-run")
    if fields["session"] != os.path.basename(os.path.dirname(os.path.abspath(path))):
        raise Invalid("session-mismatch")
    return Entry(path, fields, logs)


def read_dir(directory: str) -> tuple:
    """(valid entries, [(file name, reason)]) of one session directory."""
    valid: list = []
    invalid: list = []
    try:
        names = sorted(n for n in os.listdir(directory) if n.startswith("run."))
    except OSError:
        return valid, invalid
    for name in names:
        try:
            valid.append(parse_entry(os.path.join(directory, name)))
        except FileNotFoundError:
            continue           # its wrapper ended meanwhile
        except Invalid as e:
            invalid.append((name, str(e)))
    return valid, invalid


# ---------------------------------------------------------------- processes

_boot = None
UNREADABLE = (-1, "?", 0)      # stat_of: there, or not; is_live is false for it


def boot_id() -> str:
    """This boot's id, "" when it cannot be read."""
    global _boot
    if _boot is None:
        try:
            with open("/proc/sys/kernel/random/boot_id", encoding="ascii") as f:
                _boot = f.read().strip()
        except OSError:
            _boot = ""
    return _boot


def stat_of(pid: int):
    """(start time, state, parent) of a process, None when it is gone, or
    UNREADABLE when that cannot be told."""
    try:
        with open("/proc/%d/stat" % pid, "rb") as f:
            rest = f.read().rpartition(b") ")[2].split()
        return int(rest[19]), rest[0].decode("ascii"), int(rest[1])
    except (FileNotFoundError, ProcessLookupError):
        return None
    except (OSError, IndexError, ValueError):
        return UNREADABLE


def is_live(pid: int, start: int) -> bool:
    """Known to be that very process, and running."""
    st = stat_of(pid)
    return st not in (None, UNREADABLE) and st[0] == start and st[1] not in "ZX"


def may_live(pid: int, start: int) -> bool:
    """Not known to be gone. For every question whose "gone" starts a sweep or
    closes an entry; is_live is for the signal itself."""
    return stat_of(pid) is UNREADABLE or is_live(pid, start)


def comm_of(pid: int) -> str:
    try:
        with open("/proc/%d/comm" % pid, "rb") as f:
            raw = f.read(64).rstrip(b"\n").decode("ascii", errors="replace")
    except OSError:
        return "?"
    return re.sub(r"[^A-Za-z0-9._+-]", "?", raw) or "?"


def uid_of(pid: int):
    try:
        return os.stat("/proc/%d" % pid).st_uid
    except OSError:
        return "?"


def tokens_of(pid: int):
    """The token words a process lists; None when it lists or shows none; the
    string "undecided" for an environment that reads empty, as it does for a
    moment inside execve."""
    try:
        with open("/proc/%d/environ" % pid, "rb") as f:
            raw = f.read()
    except OSError:
        return None
    if not raw:
        return "undecided"
    for item in raw.split(b"\0"):
        if item.startswith(b"DEVAGENT_RUN_TOKEN="):
            return item.partition(b"=")[2].split(b" ")
    return None


def own_line() -> set:
    """This process and its ancestors: never signalled."""
    line = set()
    pid = os.getpid()
    while pid > 0 and pid not in line:
        line.add(pid)
        st = stat_of(pid)
        if st is UNREADABLE:
            raise OSError("cannot read this process's own ancestors")
        if st is None:
            break
        pid = st[2]
    return line


def not_ours(pid: int) -> bool:
    """In a distro: PID 1, one of WSL's /init processes, or one that cannot be
    told from them. Such a process is never signalled."""
    if pid == 1:
        return True
    try:
        return os.readlink("/proc/%d/exe" % pid) == "/init"
    except OSError:
        return True


class Scanner:
    def __init__(self, wanted, all_users: bool = False):
        self.wanted = {t.encode("ascii"): t for t in wanted}
        self.skip = own_line()
        self.uid = None if all_users else os.geteuid()
        self.looked = 0                # processes the last scan listed
        self.empty_once: set = set()

    def scan(self) -> tuple:
        """({token: {pid: start}}, whether some process is still undecided)."""
        found: dict = {t: {} for t in self.wanted.values()}
        undecided = False
        self.looked = 0
        for name in os.listdir("/proc"):
            if not name.isdigit():
                continue
            self.looked += 1
            pid = int(name)
            if pid in self.skip:
                continue
            try:
                if self.uid not in (None, os.stat("/proc/" + name).st_uid):
                    continue
            except OSError:
                continue
            st = stat_of(pid)
            if st is None or st[1] in "ZX":
                continue
            words = tokens_of(pid)
            if words is None:
                continue
            if words == "undecided":
                key = (pid, st[0])
                if key not in self.empty_once:
                    self.empty_once.add(key)
                    undecided = True
                continue
            for word in words:
                if word in self.wanted:
                    found[self.wanted[word]][pid] = st[0]
        return found, undecided


# ---------------------------------------------------------------- the sweep


class Clock:
    """The grace and the deadline of one sweep. A later request can only bring
    them nearer, so a repeated signal changes nothing."""

    def __init__(self, opts: dict):
        self.opts = opts
        self.grace_at = None
        self.end_at = None
        self.ended = False             # told that the run is over

    def request(self, mode: str) -> None:
        now = time.monotonic()
        prefix = "fast_" if mode == "fast" else ""
        grace = now + self.opts[prefix + "grace"] / 1000.0
        end = now + self.opts[prefix + "bound"] / 1000.0
        self.grace_at = grace if self.grace_at is None else min(self.grace_at, grace)
        self.end_at = end if self.end_at is None else min(self.end_at, end)
        self.ended = self.ended or mode == "normal"

    def over(self) -> bool:
        return time.monotonic() >= self.end_at


class Result:
    def __init__(self, entry: Entry):
        self.entry = entry
        self.outcome = None
        self.signalled: dict = {}      # pid -> comm
        self.facts: dict = {}          # pid -> (start, uid), of the signalled
        self.left: list = []           # pids still there
        self.clean = 0


def sweep(entries: list, clock: Clock, kill_fails: bool, pause=time.sleep,
          distro: bool = False) -> tuple:
    """End every carrier of the entries' tokens. Returns (results, timed out).
    distro: this is a WSL distro (`tokens`): root looks at every user's
    processes, and not_ours() holds."""
    results = {e.token: Result(e) for e in entries}
    scanner = Scanner(results, distro and os.geteuid() == 0)
    termed: set = set()
    tokenless_until = time.monotonic() + TOKENLESS_SECS

    def send(token: str, pid: int, start: int, sig: int) -> None:
        res = results[token]
        if not is_live(pid, start):
            return
        words = tokens_of(pid)
        if not isinstance(words, list) or token.encode("ascii") not in words:
            return
        if distro and not_ours(pid):
            return
        comm = res.signalled.get(pid) or comm_of(pid)
        res.facts.setdefault(pid, (start, uid_of(pid)))
        if not kill_fails:
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                return
            except OSError:
                pass                   # it shows up as a survivor
        res.signalled[pid] = comm

    def settle(found: dict, undecided: bool) -> None:
        """Close each entry that two scans in a row found nothing of."""
        for token, res in results.items():
            if res.outcome is not None:
                continue
            # A run process that was signalled may be ending: a large one shows an
            # empty environment for seconds after its KILL. Wait for it.
            busy = bool(found[token]) or undecided or (
                res.entry.process_live() and (
                    res.entry.process[0] in res.signalled
                    or time.monotonic() < tokenless_until))
            res.clean = 0 if busy else res.clean + 1
            if res.clean >= 2:
                close(res, [])

    def close(res: Result, left: list) -> None:
        entry = res.entry
        if not left and entry.process_live():
            left = [entry.process[0]]  # live, and it lists no token: not ours to signal
        res.left = left
        if left:
            res.outcome = "survived"
        elif res.signalled:
            res.outcome = "killed"
        elif entry.process is not None:
            st = stat_of(entry.process[0]) if entry.boot == boot_id() else None
            res.outcome = "reused" if st and st[0] != entry.process[1] else "gone"
        elif entry.wrapper_live():
            res.outcome = "not-started"
        else:
            res.outcome = "gone"
        if res.outcome in ("killed", "reused", "gone"):
            entry.remove()

    def open_entries() -> bool:
        return any(r.outcome is None for r in results.values())

    # TERM, and wait out the grace.
    next_scan = 0.0
    seen: dict = {}
    while open_entries() and time.monotonic() < min(clock.grace_at, clock.end_at):
        now = time.monotonic()
        if now >= next_scan or not any(is_live(p, s) for p, s in seen.items()):
            found, undecided = scanner.scan()
            next_scan = now + RESCAN_SECS
            seen = {}
            for token, pids in found.items():
                if results[token].outcome is not None:
                    continue
                for pid, start in pids.items():
                    seen[pid] = start
                    if (pid, start) not in termed:
                        termed.add((pid, start))
                        send(token, pid, start, signal.SIGTERM)
            settle(found, undecided)
            if not seen:
                if open_entries():
                    pause(KILL_POLL_SECS)
                continue
        pause(TERM_POLL_SECS)

    # KILL until two scans in a row are clean. A killed process cannot fork.
    while open_entries() and not clock.over():
        found, undecided = scanner.scan()
        for token, pids in found.items():
            if results[token].outcome is None:
                for pid, start in pids.items():
                    send(token, pid, start, signal.SIGKILL)
        settle(found, undecided)
        if open_entries():
            pause(KILL_POLL_SECS)

    timed_out = open_entries()
    if timed_out:
        found, _ = scanner.scan()
        for token, res in results.items():
            if res.outcome is None:
                close(res, sorted(found[token]))
    return list(results.values()), timed_out


# ---------------------------------------------------------------- verbs


def wsl_side():
    """_longrun_wsl, the Git Bash host's part; imported only there."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    try:
        import _longrun_wsl
    finally:
        del sys.path[0]
    _longrun_wsl.core = sys.modules[__name__]
    return _longrun_wsl


def cleaner():
    """_watchdog_fire's clean, its one home. Imported only where it is needed:
    `watch` and `start` run for every wrapped command. -I leaves this file's
    directory off the path."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from _watchdog_fire import clean
    return clean


def emit(*fields) -> None:
    line = "\t".join(str(f) for f in fields)
    sys.stdout.buffer.write(line.encode("utf-8", errors="replace") + b"\n")


def verb_watch(args: list, opts: dict) -> int:
    if len(args) != 1:
        raise Usage("watch takes one entry")
    path = args[0]
    clock = Clock(opts)
    wake_r, wake_w = os.pipe()
    os.set_blocking(wake_r, False)
    os.set_blocking(wake_w, False)
    signal.set_wakeup_fd(wake_w, warn_on_full_buffer=False)

    def on_signal(number, _frame) -> None:
        clock.request("normal" if number == signal.SIGUSR1 else "fast")

    for number in (signal.SIGUSR1, signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(number, on_signal)

    def pause(seconds: float) -> None:
        """Sleep, but wake for a signal (a plain sleep would resume)."""
        if select.select([wake_r], [], [], seconds)[0]:
            try:
                os.read(wake_r, 512)
            except OSError:
                pass

    if opts["now"]:
        clock.request(opts["now"])
    orphan_at = None
    while True:
        # Looked at before the entry: once the pipeline is over, nothing is appended.
        over = clock.ended or (opts["pipeline"] is not None and not may_live(*opts["pipeline"]))
        try:
            entry = parse_entry(path)
        except FileNotFoundError:
            return 0
        except Invalid:
            return 5
        if entry.process is not None:
            while clock.end_at is None and entry.process_live():
                pause(POLL_SECS)
            break
        if over:
            break
        if clock.end_at is not None and clock.over():
            return 5
        if entry.wrapper_live():
            orphan_at = None
        else:
            now = time.monotonic()
            orphan_at = orphan_at or now + ORPHAN_SECS
            if now >= orphan_at:
                return 5
        pause(POLL_SECS if clock.end_at is None else KILL_POLL_SECS)
    if clock.end_at is None:
        clock.request("normal")

    results, _ = sweep([entry], clock, opts["kill_fails"], pause)
    res = results[0]
    lines = ["%s %d %s\n" % ("survived" if pid in res.left else "ended", pid, comm)
             for pid, comm in sorted(res.signalled.items())]
    lines += ["survived %d %s\n" % (pid, comm_of(pid))
              for pid in res.left if pid not in res.signalled]
    if lines:
        left = os.path.join(os.path.dirname(path), "left." + entry.run)
        try:
            fd = os.open(left, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="ascii") as f:
                f.writelines(lines)
        except OSError:
            pass
    if res.left:
        return 4
    entry.remove()
    return 3 if res.signalled else 0


def verb_start(args: list, opts: dict) -> int:
    if len(args) != 2:
        raise Usage("start takes a session directory and its id")
    directory, session = args
    entries = [e for e in read_dir(directory)[0] if e.session == session]
    carried = set(opts["carried"])
    for e in entries:
        if e.token in carried and e.wrapper_live():
            print("nested " + e.token)
            return 0
    print("top")
    sys.stdout.flush()
    orphans = [e for e in entries if e.token not in carried and not e.wrapper_live()]
    if orphans:
        clock = Clock(opts)
        clock.request("normal")
        results, _ = sweep(orphans, clock, opts["kill_fails"])
        count = [sum(r.outcome == o for r in results)
                 for o in ("killed", "gone", "reused", "survived")]
        print("orphans %d %d %d %d" % tuple(count))
    return 0


def verb_list(args: list, _opts: dict) -> int:
    if len(args) != 1:
        raise Usage("list takes the watchdog directory")
    clean = cleaner()
    try:
        names = sorted(os.listdir(args[0]))
    except OSError:
        return 0
    for name in names:
        if not FIELD_RE["session"].fullmatch(name):
            continue
        valid, invalid = read_dir(os.path.join(args[0], name))
        for e in valid:
            if not e.wrapper_live():
                emit("gone-gitbash" if e.gitbash else "gone", e.session, e.project, e.issue, e.run,
                     "none" if e.process is None else e.process[0] if e.process_live() else "-",
                     e.logs[0] if e.logs else "-")
        for file_name, reason in invalid:
            emit("invalid", name, clean(file_name), reason)
    return 0


def verb_prunable(args: list, _opts: dict) -> int:
    if not args:
        raise Usage("prunable takes session directories")
    owned = [read_dir(d)[0] for d in args]
    # Not for a Git Bash entry: every wrapper asks this at its start, an attended
    # one too, and a look inside WSL is neither free nor wanted there.
    tokens = [e.token for entries in owned for e in entries if not e.gitbash]
    found = Scanner(tokens).scan()[0] if tokens else {}
    for index, entries in enumerate(owned):
        if not any(e.wrapper_live() or e.process_live() or found.get(e.token) for e in entries):
            print(index)
    return 0


def verb_fire(args: list, opts: dict) -> int:
    if len(args) != 4:
        raise Usage("fire takes a session directory, its id, a project and an issue")
    clean = cleaner()
    directory, session, project, issue = args
    valid, invalid = read_dir(directory)
    valid = [e for e in valid if e.session == session]
    mine = [e for e in valid if e.project == project and e.issue == issue]
    timed_out = False
    if mine:
        clock = Clock(opts)
        clock.request("normal")
        results, timed_out = sweep(mine, clock, opts["kill_fails"])
        for r in results:
            e = r.entry
            pid, start = e.process if e.process else ("-", "-")
            emit("entry", r.outcome, e.run, e.wrapper[0], e.wrapper[1], pid, start,
                 ",".join(str(p) for p in r.left) or "-",
                 clean(e.cmd)[:COMMAND_MAX_CODEPOINTS] or "-")
    for name, reason in invalid:
        emit("invalid", clean(name), reason)
    if len(valid) > len(mine):
        emit("other", len(valid) - len(mine))
    if timed_out:
        emit("timeout")
    return 0


class Bare:
    """A token with no entry behind it, as sweep() sees one."""
    process = None

    def __init__(self, token: str):
        self.token = token

    def wrapper_live(self) -> bool:
        return False

    process_live = wrapper_live

    def remove(self) -> None:
        pass


def verb_tokens(args: list, opts: dict) -> int:
    tokens = list(dict.fromkeys(args))
    if not 0 < len(tokens) <= TOKENS_MAX or not all(TOKEN_RE.fullmatch(t) for t in tokens):
        raise Usage("tokens takes 1 to %d tokens" % TOKENS_MAX)
    emit("scan", 1, os.geteuid())
    scanner = Scanner(tokens, os.geteuid() == 0)
    if opts["look"]:
        found, undecided = scanner.scan()
        if undecided:
            time.sleep(TERM_POLL_SECS)
            found = scanner.scan()[0]
        for token in tokens:
            for pid, start in sorted(found[token].items()):
                emit("proc", token, pid, start, uid_of(pid), "seen", comm_of(pid))
        for token in tokens:
            emit("done", token, "survived" if found[token] else "gone")
        emit("end", scanner.looked)
        return 0
    clock = Clock(opts)
    clock.request("normal")
    results, _ = sweep([Bare(t) for t in tokens], clock, opts["kill_fails"], distro=True)
    for res in results:
        for pid in sorted(set(res.signalled) | set(res.left)):
            start, uid = res.facts.get(pid) or ((stat_of(pid) or UNREADABLE)[0], uid_of(pid))
            emit("proc", res.entry.token, pid, start, uid,
                 "survived" if pid in res.left else "ended",
                 res.signalled.get(pid) or comm_of(pid))
    for res in results:
        emit("done", res.entry.token, res.outcome)
    scanner.scan()
    emit("end", scanner.looked)
    return 0


VERBS = {"tokens": verb_tokens, "watch": verb_watch, "start": verb_start, "list": verb_list,
         "prunable": verb_prunable, "fire": verb_fire}
GITBASH_VERBS = {"exit": "verb_exit", "start": "verb_start", "fire": "verb_fire",
                 "guard": "verb_guard"}
MS_OPTS = {"--grace-ms": "grace", "--bound-ms": "bound",
           "--fast-grace-ms": "fast_grace", "--fast-bound-ms": "fast_bound",
           "--wsl-bound-ms": "wsl_bound"}
TEXT_OPTS = {"--config": "config", "--pid-file": "pid_file", "--test-wsl-stub": "stub"}
PAIR_OPTS = {"--pipeline": "pipeline", "--wrapper": "wrapper"}


# The grace between TERM and KILL, and the most a sweep takes, in ms. The fast pair
# is for a wrapper that was told to stop: Claude Code kills outright about
# 1.0-1.4 s after its TERM (measured 2026-12-23, 2.1.357), so it has less.
def main(argv: list) -> int:
    opts = {"grace": 2000, "bound": 6000, "fast_grace": 250, "fast_bound": 700,
            "kill_fails": False, "look": False, "now": None, "pipeline": None, "carried": [],
            "config": None, "self": None, "wrapper": None, "pid_file": None,
            "wsl_bound": None, "stub": None, "lxss": None, "guard_idle": False}
    global HOST
    args: list = []
    rest = argv[1:]
    while rest:
        word = rest.pop(0)
        if word == "--test-kill-fails":
            opts["kill_fails"] = True
        elif word == "--look":
            opts["look"] = True
        elif word == "--test-guard-idle":
            opts["guard_idle"] = True
        elif word in MS_OPTS or word in TEXT_OPTS or word in PAIR_OPTS or word in (
                "--now", "--carried", "--self", "--test-lxss", "--test-host"):
            if not rest:
                raise Usage(word + " needs a value")
            value = rest.pop(0)
            if word in MS_OPTS:
                if not re.fullmatch(r"[0-9]{1,6}", value):
                    raise Usage(word + " takes milliseconds")
                opts[MS_OPTS[word]] = int(value)
            elif word in TEXT_OPTS:
                opts[TEXT_OPTS[word]] = value
            elif word == "--now":
                if value not in ("normal", "fast"):
                    raise Usage("--now takes normal or fast")
                opts["now"] = value
            elif word in PAIR_OPTS:
                if not re.fullmatch(r"[0-9]{1,10}:[0-9]{1,20}", value):
                    raise Usage(word + " takes <pid>:<start>")
                opts[PAIR_OPTS[word]] = tuple(int(n) for n in value.split(":"))
            elif word == "--self":
                if not re.fullmatch(r"[0-9]{1,10}", value):
                    raise Usage("--self takes a PID")
                opts["self"] = int(value)
            elif word == "--test-lxss":
                if value not in ("present", "absent"):
                    raise Usage("--test-lxss takes present or absent")
                opts["lxss"] = value
            elif word == "--test-host":
                if value != "gitbash":
                    raise Usage("--test-host takes gitbash")
                HOST = value
            else:
                if not TOKEN_RE.fullmatch(value):
                    raise Usage("--carried takes a token")
                opts["carried"].append(value)
        elif word.startswith("--"):
            raise Usage("unknown option " + word)
        else:
            args.append(word)
    verbs = dict(VERBS)
    if HOST == "gitbash":
        del verbs["watch"]
        side = wsl_side()
        verbs.update((name, getattr(side, function)) for name, function in GITBASH_VERBS.items())
    if not argv or argv[0] not in verbs:
        raise Usage("a verb: " + ", ".join(verbs))
    code = verbs[argv[0]](args, opts)
    sys.stdout.flush()
    return code


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Usage as error:
        print("_longrun_sweep.py: usage: %s" % error, file=sys.stderr)
        sys.exit(2)
