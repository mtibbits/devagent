"""scripts/lib/_longrun_wsl.py — #974: the run sweeper on a Git Bash host.

There a run's processes inside WSL are another kernel's: this side lists the
running distros and has each one run _longrun_sweep.py's `tokens` verb. The
run's native Windows processes are not ended (#975); they are only looked at.
Imported by _longrun_sweep.py (`wsl_side`), which reads the entries and holds
the command line. Runs under a native Windows python; on Linux under a test
seam, where a process is known by its /proc start time.

A Git Bash entry has host=gitbash and wsl=present|absent (was WSL installed when
the run began) and no boot. Its PIDs are Windows PIDs, their start times creation
times (FILETIME). The file never changes once written. Beside it, each written
whole by one writer and removed with it:

    proc.<run>   <pid> <creation>, the command's own process (from the guard)
    wsl.<run>    seen=<distro>:<pid>:<start>:<comm>, the first process a scan
                 found, and failed=|timeout=<distro> lines. For people: no kill
                 target.
    guard.<run>  <pid> <creation> of the guard, while it lives

    exit <entry> --now normal|fast      0 nothing found, 3 all ended, 4 survivor
    guard <entry> --wrapper <pid>:<creation> --pid-file <path>

start and fire are _longrun_sweep.py's; what they do here is announce, end and
fire_rows. All four need --config <config.toml> for the distros never scanned. The
engine's own timer bounds every call, so an exit code after it says nothing.
"""
from __future__ import annotations

import collections
import ctypes
import os
import pathlib
import re
import subprocess
import sys
import time

core = None                    # _longrun_sweep, set by its wsl_side()

LIST_SECS = 5
# (a whole WSL part, one distro call, timeout(1) inside the distro), in seconds
LIMITS = {"normal": (15, 10, 8), "fast": (6, 4, 3)}
SETTLE_SECS = 1.0              # after a kill, for the command's own process to end
PID_FILE_SECS = 15.0           # the guard: how long the wrapper may take to name it
COMM_RE = re.compile(r"[A-Za-z0-9._+?-]{1,64}")
NAME = "DEVAGENT_RUN_TOKEN"

Proc = collections.namedtuple("Proc", "distro pid start state comm")


class Part:
    """What a scan says of one run's processes inside WSL."""

    def __init__(self):
        self.procs: list = []
        self.notes: list = []
        self.states: set = set()
        self.failed = False            # some answer is missing: never "gone"

    @property
    def outcome(self) -> str:
        if self.failed or "survived" in self.states:
            return "survived"
        return "killed" if "killed" in self.states else "gone"

    def fail(self, note: str) -> None:
        self.failed = True
        self.note(note)

    def note(self, note: str) -> None:
        if note not in self.notes:
            self.notes.append(note)


# ---------------------------------------------------------------- processes


class _UnicodeString(ctypes.Structure):
    _fields_ = [("Length", ctypes.c_ushort), ("MaximumLength", ctypes.c_ushort),
                ("Buffer", ctypes.c_void_p)]


class _ProcessInfo(ctypes.Structure):
    """The head of SYSTEM_PROCESS_INFORMATION."""
    _fields_ = [("NextEntryOffset", ctypes.c_uint32), ("NumberOfThreads", ctypes.c_uint32),
                ("WorkingSetPrivateSize", ctypes.c_int64), ("HardFaultCount", ctypes.c_uint32),
                ("NumberOfThreadsHighWatermark", ctypes.c_uint32), ("CycleTime", ctypes.c_uint64),
                ("CreateTime", ctypes.c_int64), ("UserTime", ctypes.c_int64),
                ("KernelTime", ctypes.c_int64), ("ImageName", _UnicodeString),
                ("BasePriority", ctypes.c_int32), ("UniqueProcessId", ctypes.c_void_p)]


def _kernel32():
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.GetCurrentProcess.restype = ctypes.c_void_p
    k.OpenProcess.restype = ctypes.c_void_p
    k.OpenProcess.argtypes = [ctypes.c_uint32, ctypes.c_int, ctypes.c_uint32]
    k.GetProcessTimes.argtypes = [ctypes.c_void_p] + [ctypes.POINTER(ctypes.c_int64)] * 4
    k.WaitForSingleObject.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
    k.WaitForSingleObject.restype = ctypes.c_uint32
    return k


def own_creation() -> int:
    k = _kernel32()
    times = [ctypes.c_int64() for _ in range(4)]
    if not k.GetProcessTimes(k.GetCurrentProcess(), *[ctypes.byref(t) for t in times]):
        return 0
    return times[0].value


def _windows_snapshot():
    query = ctypes.WinDLL("ntdll").NtQuerySystemInformation
    query.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p]
    query.restype = ctypes.c_uint32
    size = 1 << 20
    while True:
        buf = ctypes.create_string_buffer(size)
        status = query(5, buf, size, None)
        if status != 0xC0000004:       # STATUS_INFO_LENGTH_MISMATCH
            break
        size *= 2
        if size > 1 << 28:
            return None
    if status:
        return None
    found: dict = {}
    offset = 0
    while offset + ctypes.sizeof(_ProcessInfo) <= size:
        info = _ProcessInfo.from_buffer(buf, offset)
        if info.NumberOfThreads:       # an ended process stays listed while a handle is open
            found[info.UniqueProcessId or 0] = info.CreateTime
        if not info.NextEntryOffset:
            break
        offset += info.NextEntryOffset
    # A layout read wrongly would call every process gone.
    return found if found.get(os.getpid()) == own_creation() else None


def snapshot():
    """{pid: start time} of every running process, or None when that cannot be
    told. It opens no process: about half of a host's refuse it."""
    if os.name == "nt":
        try:
            return _windows_snapshot()
        except (OSError, ValueError, AttributeError):
            return None
    found = {}
    for name in os.listdir("/proc"):
        st = core.stat_of(int(name)) if name.isdigit() else None
        if st is not None and st[1] not in "ZX":
            found[int(name)] = st[0]
    return found


_listed: list = []             # the process list may_live goes by, once taken


def look_again() -> None:
    """Called for each entry read, and after a wait."""
    _listed.clear()


def may_live(pid: int, start: int) -> bool:
    """Not known to be gone. One list serves every entry read before it: when it
    has aged it can only call an ended process live."""
    if not _listed:
        _listed.append(snapshot())
    return _listed[0] is None or _listed[0].get(pid) == start


def unix_us(creation: int):
    """A creation time in microseconds since 1970, None where it is another clock's."""
    return (creation - 116444736000000000) // 10 if os.name == "nt" else None


# ---------------------------------------------------------------- files


def _retry(action) -> bool:
    """Windows refuses to replace or remove a file that a reader has open."""
    for attempt in range(10):
        try:
            action()
            return True
        except FileNotFoundError:
            return False
        except PermissionError:
            if os.name != "nt" or attempt == 9:
                return False
            time.sleep(0.05)
        except OSError:
            return False
    return False


def sibling(entry, prefix: str) -> str:
    return os.path.join(os.path.dirname(entry.path), prefix + entry.run)


def write_whole(path: str, data: bytes) -> bool:
    tmp = os.path.join(os.path.dirname(path), ".%s.%d.tmp" % (os.path.basename(path), os.getpid()))
    try:
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
            f.write(data)
    except OSError:
        return False
    if _retry(lambda: os.replace(tmp, path)):
        return True
    _retry(lambda: os.unlink(tmp))
    return False


def write_sibling(entry, prefix: str, data: bytes) -> None:
    """A remover takes the entry first, so a file that comes too late sees the
    entry gone and removes itself."""
    path = sibling(entry, prefix)
    write_whole(path, data)
    if not os.path.exists(entry.path):
        _retry(lambda: os.unlink(path))


def remove(entry) -> None:
    _retry(lambda: os.unlink(entry.path))
    if not os.path.exists(entry.path):
        for prefix in ("proc.", "wsl.", "exec.", "pid."):
            _retry(lambda p=prefix: os.unlink(sibling(entry, p)))


def read_pair(path: str):
    """The two numbers of a one-line file, a PID first: None when there is no such
    file, "unknown" when it cannot be read."""
    try:
        with open(path, "rb") as f:
            m = re.fullmatch(rb"([1-9][0-9]{0,9}) ([0-9]{1,18})\n", f.read(64))
    except FileNotFoundError:
        return None
    except OSError:
        return "unknown"
    return (int(m.group(1)), int(m.group(2))) if m else "unknown"


def process_of(entry_path: str, run: str):
    """The command's own process, (pid, start), as read_pair."""
    return read_pair(os.path.join(os.path.dirname(entry_path), "proc." + run))


# ---------------------------------------------------------------- wsl.exe


def installed(opts: dict) -> bool:
    """Whether this user has a distro. A read that fails says yes."""
    if opts["lxss"]:
        return opts["lxss"] == "present"
    if os.name != "nt":
        return True
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER,
                            r"Software\Microsoft\Windows\CurrentVersion\Lxss") as lxss:
            for index in range(winreg.QueryInfoKey(lxss)[0]):
                with winreg.OpenKey(lxss, winreg.EnumKey(lxss, index)) as distro:
                    try:
                        winreg.QueryValueEx(distro, "DistributionName")
                        return True
                    except FileNotFoundError:
                        pass
        return False
    except FileNotFoundError:
        return False
    except OSError:
        return True


def system_dir() -> str:
    """Windows redirects a 32-bit process's System32, where wsl.exe is not."""
    name = "System32" if sys.maxsize > 2 ** 32 else "Sysnative"
    return os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), name)


def wsl_argv(opts: dict):
    """The words that start wsl.exe, None when this host has none."""
    if opts["stub"]:
        return [sys.executable, "-B", opts["stub"]] if os.path.isfile(opts["stub"]) else None
    path = os.path.join(system_dir(), "wsl.exe")
    return [path] if os.path.isfile(path) else None


def own_env() -> dict:
    """The environment of the sweeper's own calls: they are not the run's."""
    env = {k: v for k, v in os.environ.items() if k.upper() != NAME}
    if "WSLENV" in env:
        env["WSLENV"] = ":".join(item for item in env["WSLENV"].split(":")
                                 if item.partition("/")[0] != NAME)
    env["WSL_UTF8"] = "1"
    return env


def run(argv: list, stdin_path, timeout: float, env: dict) -> tuple:
    """(exit code, stdout); the code is None when the timer fired. stdin is a file:
    a program that never reads a pipe would hold the writer past the timer."""
    try:
        with open(stdin_path or os.devnull, "rb") as source:
            child = subprocess.Popen(argv, stdin=source, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, env=env,
                                     creationflags=0x08000000 if os.name == "nt" else 0)
            try:
                out, _ = child.communicate(timeout=timeout)
                return child.returncode, out
            except subprocess.TimeoutExpired:
                child.kill()
                try:
                    child.communicate(timeout=1)
                except subprocess.TimeoutExpired:
                    pass
                return None, b""
    except OSError:
        return 127, b""


def fold(name: str) -> str:
    """WSL matches names in any case; ASCII only, so no other letter becomes one."""
    return "".join(chr(ord(c) + 32) if "A" <= c <= "Z" else c for c in name)


def excluded_names(opts: dict):
    """The folded names of [defaults] watchdog_wsl_exclude, None when unreadable."""
    path = opts["config"]
    if not os.path.exists(path):
        return set()
    try:
        value = core.beside("_toml")._load(pathlib.Path(path), retry=True).get("defaults", {}).get(
            "watchdog_wsl_exclude", [])
    except Exception:                  # whatever breaks the read, the list is not known
        return None
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        return None
    return {fold(v) for v in value}


def listing(argv: list, never, deadline: float, whole: Part) -> list:
    """The running distros that may be scanned, without those in never; what went
    wrong goes in whole."""
    left = max(0.1, min(LIST_SECS, deadline - time.monotonic()))
    code, raw = run(argv + ["--list", "--running", "--quiet"], None, left, own_env())
    if code is None:
        whole.fail("list-timeout")
        return []
    if code != 0:
        whole.fail("list-failed")
        return []
    try:
        text = raw.decode("utf-16-le" if b"\0" in raw else "utf-8").lstrip("\ufeff")
    except UnicodeDecodeError:
        whole.fail("list-unparseable")
        return []
    names = [n[:-1] if n.endswith("\r") else n for n in text.split("\n")]
    names = [n for n in names if n]
    if not names:
        return []
    if never is None:
        whole.fail("exclude-unreadable")
        return []
    allowed = [n for n in names if fold(n) not in never]
    if len(allowed) < len(names):
        whole.note("excluded=%d" % (len(names) - len(allowed)))
    valid = [n for n in allowed if core.DISTRO_RE.fullmatch(n)]
    if len(valid) < len(allowed):
        whole.fail("bad-name")
    return valid


def parse_answer(raw: bytes, tokens: list, distro: str):
    """({token: state}, {token: [Proc]}) of a whole answer, else None."""
    try:
        rows = [line.rstrip("\r").split("\t") for line in raw.decode("ascii").splitlines()]
    except UnicodeDecodeError:
        return None
    if len(rows) < 2 or rows[0][:2] != ["scan", "1"] or len(rows[0]) != 3 or not rows[0][2].isdigit():
        return None
    if rows[-1][0] != "end" or len(rows[-1]) != 2 or not rows[-1][1].isdigit():
        return None
    states: dict = {}
    procs: dict = {t: [] for t in tokens}
    for row in rows[1:-1]:
        if row[0] == "done" and len(row) == 3 and row[1] in procs and row[1] not in states \
                and row[2] in ("killed", "gone", "survived"):
            states[row[1]] = row[2]
        elif row[0] == "proc" and len(row) == 7 and row[1] in procs and row[2].isdigit() \
                and re.fullmatch(r"-?[0-9]{1,20}", row[3]) and re.fullmatch(r"[0-9]{1,10}|\?", row[4]) \
                and row[5] in ("ended", "survived") and COMM_RE.fullmatch(row[6]):
            procs[row[1]].append(Proc(distro, int(row[2]), int(row[3]), row[5], row[6]))
        else:
            return None
    return (states, procs) if len(states) == len(tokens) else None


def scan(argv: list, opts: dict, distro: str, tokens: list, mode: str, deadline: float) -> tuple:
    """(answer or None, note or None) for these tokens in one running distro. The
    default user is asked only when root was refused: it does not see root's
    processes, so its "gone" is no answer to a scan that broke off."""
    _, call, inner = LIMITS[mode]
    prefix = "fast_" if mode == "fast" else ""
    for user in (["-u", "root"], []):
        left = deadline - time.monotonic()
        inside = min(inner, int(left) - 1)
        if inside < 1:
            return None, "late=" + distro
        words = argv + ["-d", distro] + user + [
            "-e", "timeout", "-k", "1", str(inside), "python3", "-I", "-B", "-", "tokens"]
        words += ["--grace-ms", str(opts[prefix + "grace"]), "--bound-ms", str(opts[prefix + "bound"])]
        if opts["kill_fails"]:
            words.append("--test-kill-fails")
        words += ["--"] + tokens       # a token may start with a dash
        code, raw = run(words, os.path.abspath(core.__file__), min(call, left), own_env())
        if code in (None, 124, 137):   # this side's timer, or timeout(1)'s TERM or KILL
            return None, "timeout=" + distro
        answer = parse_answer(raw, tokens, distro)
        if answer:
            return answer, None if user else "noroot=" + distro
        if raw.startswith(b"scan\t"):
            break
    return None, "failed=" + distro


def clear(opts: dict, entries: list, mode: str) -> dict:
    """End what the entries' runs left inside WSL. {token: Part}."""
    parts = {e.token: Part() for e in entries}
    ask = [e for e in entries if e.wsl == "present"]
    argv = wsl_argv(opts) if ask else None
    for e in entries:
        if e.wsl != "present" or argv is None:
            parts[e.token].note("no-wsl")
    if argv is None:
        return parts
    seconds = LIMITS[mode][0] if opts["wsl_bound"] is None else opts["wsl_bound"] / 1000.0
    deadline = time.monotonic() + seconds
    whole = Part()
    never = excluded_names(opts)
    if never and "*" in never:
        whole.note("off")
        names = []
    else:
        names = listing(argv, never, deadline, whole)
    for e in ask:
        parts[e.token].notes = list(whole.notes)
        parts[e.token].failed = whole.failed
    hints = {fold(e.hint) for e in ask if e.hint}
    names.sort(key=lambda n: fold(n) not in hints)
    ask.sort(key=lambda e: tuple(int(n) for n in e.run.split("-")), reverse=True)
    for distro in names:
        answer = note = None
        for at in range(0, len(ask), core.TOKENS_MAX):
            tokens = [e.token for e in ask[at:at + core.TOKENS_MAX]]
            if answer or not at:       # a distro that failed once is not asked again
                answer, note = scan(argv, opts, distro, tokens, mode, deadline)
            for token in tokens:
                part = parts[token]
                if answer is None:
                    part.fail(note)
                    continue
                if note:
                    part.note(note)
                part.states.add(answer[0][token])
                part.procs += answer[1][token]
    return parts


# ---------------------------------------------------------------- what follows


def text_of(note: str) -> str:
    """A note in the words of the log and of STUCK."""
    key, _, value = note.partition("=")
    return {
        "no-wsl": "WSL was not installed when it started",
        "off": "WSL is not scanned (watchdog_wsl_exclude holds *)",
        "excluded": value + " excluded, not scanned",
        "list-timeout": "the listing timed out",
        "list-failed": "the listing failed",
        "list-unparseable": "the listing could not be read",
        "bad-name": "a listed name is not a distro name",
        "exclude-unreadable": "the exclusion list could not be read",
        "failed": "scan failed in " + value
        + " (it needs python3 and timeout there; watchdog_wsl_exclude leaves a distro out)",
        "timeout": value + " did not answer in time",
        "late": value + " was not reached in time",
        "noroot": "scan ran without root in " + value,
    }[key]


def record(entry, part: Part) -> None:
    """wsl.<run>: the first process ever found stays."""
    lines = []
    try:
        with open(sibling(entry, "wsl."), "rb") as f:
            lines = [ln for ln in f.read(4096).split(b"\n") if ln.startswith(b"seen=")][:1]
    except OSError:
        pass
    if not lines and part.procs:
        p = part.procs[0]
        lines = [("seen=%s:%d:%d:%s" % (p.distro, p.pid, p.start, p.comm)).encode()]
    lines += [n.encode() for n in part.notes if n.startswith(("failed=", "timeout="))]
    if lines:
        write_sibling(entry, "wsl.", b"\n".join(lines) + b"\n")


def settle(entries: list, parts: dict) -> None:
    """wsl.exe ends a moment after the last process it waited for."""
    end = time.monotonic() + SETTLE_SECS
    look_again()
    while any(parts[e.token].outcome == "killed" and e.process_live() for e in entries) \
            and time.monotonic() < end:
        time.sleep(0.05)
        look_again()


def close(entry, part: Part) -> None:
    """After a sweep by anyone but the run's own wrapper."""
    if not entry.wrapper_live():
        _retry(lambda: os.unlink(sibling(entry, "left.")))
        if part.outcome != "survived" and not entry.process_live():
            remove(entry)


def need_config(opts: dict) -> None:
    if opts["config"] is None:
        raise core.Usage("this verb needs --config")


def verb_exit(args: list, opts: dict) -> int:
    need_config(opts)
    if len(args) != 1 or not opts["now"]:
        raise core.Usage("exit takes one entry and --now")
    try:
        entry = core.parse_entry(args[0])
    except FileNotFoundError:
        return 0
    except core.Invalid:
        return 5
    parts = clear(opts, [entry], opts["now"])
    part = parts[entry.token]
    record(entry, part)
    lines = ["%s %s:%d %s\n" % (p.state, p.distro, p.pid, p.comm) for p in part.procs]
    lines += ["note %s\n" % text_of(n) for n in part.notes if not n.startswith(("no-wsl", "off", "excluded="))]
    if lines:
        write_whole(sibling(entry, "left."), "".join(lines).encode())
    if part.outcome == "survived":
        return 4
    # The caller is the wrapper, about to end. Told to stop, it leaves a command
    # that may still start something in WSL.
    if opts["now"] == "normal":
        remove(entry)
    else:
        settle([entry], parts)
        if not entry.process_live():
            remove(entry)
    return 3 if part.outcome == "killed" else 0


def announce(opts: dict) -> None:
    """start's words to a wrapper that will write an entry."""
    if opts["self"] is not None:
        mine = (snapshot() or {}).get(opts["self"])
        if mine:
            core.emit("self %d" % mine)
        core.emit("wsl " + ("present" if installed(opts) else "absent"))


def end(entries: list, opts: dict) -> dict:
    """Sweep runs whose wrapper may be gone. {token: Part}."""
    parts = clear(opts, entries, "normal")
    for e in entries:
        record(e, parts[e.token])
    settle(entries, parts)
    for e in entries:
        close(e, parts[e.token])
    return parts


def fire_rows(entries: list, opts: dict, clean) -> bool:
    """End the entries' runs and print fire's rows; True when time ran out. Rows:
    wsl, then the run's wslproc (a process) and wslnote (a note in words)."""
    parts = end(entries, opts)
    for e in entries:
        part = parts[e.token]
        pid, start = e.process or ("-", "-")
        left = ["%s:%d" % (p.distro, p.pid) for p in part.procs if p.state == "survived"]
        core.emit("wsl", part.outcome, e.run,
                  "live" if e.wrapper_live() else "gone", e.wrapper[0], e.wrapper[1],
                  "live" if e.process_live() else "gone" if e.process else "none", pid, start,
                  ",".join(left) or "-", ",".join(part.notes) or "-",
                  clean(e.cmd)[:core.COMMAND_MAX_CODEPOINTS] or "-")
        for p in part.procs:
            core.emit("wslproc", e.run, "%s:%d" % (p.distro, p.pid), p.start, p.state, p.comm)
        for note in part.notes:
            core.emit("wslnote", e.run, text_of(note))
    return any(n.startswith("late=") for part in parts.values() for n in part.notes)


# ---------------------------------------------------------------- the guard


class Watch:
    """Waits for the wrapper to end."""

    def __init__(self, pid: int, start: int):
        self.who = (pid, start)
        self.kernel = _kernel32() if os.name == "nt" else None
        # SYNCHRONIZE; opened before the look, so the PID cannot pass to another
        self.handle = self.kernel.OpenProcess(0x00100000, 0, pid) if self.kernel else None
        self.known = False             # the handle is the wrapper's

    def ended(self, seconds: float) -> bool:
        if not self.known:
            listed = snapshot()
            if listed is not None and listed.get(self.who[0]) != self.who[1]:
                return True
            self.known = bool(self.handle) and listed is not None
        if self.handle:
            return self.kernel.WaitForSingleObject(self.handle, int(seconds * 1000)) == 0
        time.sleep(min(seconds, 0.2))
        return False


def note_process(entry, pid_file: str) -> bool:
    """Record the command's own process once the wrapper has named it. False: not
    yet. A process that began after the wrapper read its PID is another one."""
    named = read_pair(pid_file)
    listed = snapshot() if isinstance(named, tuple) else None
    if listed is None:
        return False
    pid, stamp = named
    start = listed.get(pid)
    began = None if start is None else unix_us(start)
    if start is not None and (began is None or began <= stamp):
        write_sibling(entry, "proc.", b"%d %d\n" % (pid, start))
    return True


def verb_guard(args: list, opts: dict) -> int:
    need_config(opts)
    if len(args) != 1 or not opts["wrapper"] or not opts["pid_file"]:
        raise core.Usage("guard takes one entry, --wrapper and --pid-file")
    path, pid_file = os.path.abspath(args[0]), os.path.abspath(opts["pid_file"])
    opts = dict(opts, config=os.path.abspath(opts["config"]))
    try:
        entry = core.parse_entry(path)
    except (FileNotFoundError, core.Invalid):
        return 0
    os.chdir(os.environ.get("SystemRoot", "/") if os.name == "nt" else "/")
    mine = (snapshot() or {}).get(os.getpid(), 0)
    write_sibling(entry, "guard.", b"%d %d\n" % (os.getpid(), mine))
    try:
        watch = Watch(*opts["wrapper"])
        until = time.monotonic() + PID_FILE_SECS
        noted = False
        while True:
            noted = noted or note_process(entry, pid_file) or time.monotonic() > until
            if not os.path.exists(path):
                return 0
            if watch.ended(1.0 if noted else 0.1):
                break
        if not noted:
            note_process(entry, pid_file)
        if opts["guard_idle"]:
            return 0
        try:
            entry = core.parse_entry(path)
        except (FileNotFoundError, core.Invalid):
            return 0
        end([entry], opts)
        return 0
    finally:
        _retry(lambda: os.unlink(sibling(entry, "guard.")))
