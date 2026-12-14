#!/usr/bin/env python3
"""scripts/ci/_suite_timing_watch.py — #1268: the memory and leftover-process watcher
behind `suite-timing.sh profile --mem` and `suite-timing.sh mem-run`. Internal to that
script; stdlib only; run as `python3 -I -B`.

  _suite_timing_watch.py --probe
      rc 0 only when this process's own cgroup (the /proc/self/cgroup "0::" line,
      under /sys/fs/cgroup) has a readable memory.peak and memory.stat.

  _suite_timing_watch.py --record <file> --label <label> --mode <cgroup|pss>
      --interval-ms <n> --leftover-secs <n> [--leftovers <file>] [--series <file>]
      [--cgroup-dir <dir>] -- <cmd>...
      Makes itself a child subreaper, fork/execs <cmd> (stdin, stdout and stderr passed
      through; it never writes to them), samples memory every <interval-ms>, and after
      <cmd> exits ends every process still alive under it (reparented, setsid or env -i
      ones included). Appends ONE line to <file> when all is done:
        <label> <rc> <wall_ms> <mode> <peak_kb> <anon_kb> <cache_kb> <cache_end_kb>
        <scratch_kb> <pump_kb> <left> <samples> <self_kb>
      and one "<label> <comm> <outlived_ms|>=<cap_ms>> <exited|killed>" line per
      leftover to --leftovers. Exits with <cmd>'s rc (128+sig when a signal ended it,
      127 when it is not found), or 128+sig when TERM, INT or HUP reached the watcher
      (it forwards TERM to <cmd> and still ends the leftovers and writes its line).

A leftover is counted by its topmost process: a process alive after <cmd> exits whose
parent is the watcher (an orphan reparented to the subreaper). Its children are ended
with it but not counted; a child whose leftover parent exits first becomes a leftover
in its turn. Only /proc/<pid>/comm names a leftover; argv and environ are read in
memory only (pump and scratch) and never written.
"""
import argparse
import ctypes
import os
import select
import signal
import stat
import sys
import threading
import time

PR_SET_CHILD_SUBREAPER = 36
CG_ROOT = "/sys/fs/cgroup"
PUMP_SUFFIX = b"/_longrun_pump.py"
SCRATCH_KEY = b"BATS_RUN_TMPDIR="


def read_bytes(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        return None


def own_cgroup_dir():
    data = read_bytes("/proc/self/cgroup")
    if data is None:
        return None
    for line in data.splitlines():
        if line.startswith(b"0::"):
            return CG_ROOT + line[3:].decode("utf-8", "replace").rstrip()
    return None


def probe():
    d = own_cgroup_dir()
    if d is None:
        print("suite-timing watch: no cgroup v2 line in /proc/self/cgroup", file=sys.stderr)
        return 1
    for name in ("memory.peak", "memory.stat"):
        if read_bytes(os.path.join(d, name)) is None:
            print("suite-timing watch: %s/%s is not readable" % (d, name), file=sys.stderr)
            return 1
    return 0


def stat_of(pid):
    """(comm, state, ppid, starttime) from /proc/<pid>/stat, or None."""
    data = read_bytes("/proc/%d/stat" % pid)
    if data is None:
        return None
    lp, rp = data.find(b"("), data.rfind(b")")
    if lp < 0 or rp < 0:
        return None
    rest = data[rp + 2:].split()
    if len(rest) < 20:
        return None
    # rest[0] is field 3 (state); field 4 is ppid; field 22 is starttime.
    return data[lp + 1:rp], rest[0], int(rest[1]), int(rest[19])


def all_procs():
    """{pid: (comm, state, ppid, starttime)} for every readable /proc/<pid>/stat."""
    out = {}
    try:
        names = os.listdir("/proc")
    except OSError:
        return out
    for n in names:
        if n.isdigit():
            s = stat_of(int(n))
            if s is not None:
                out[int(n)] = s
    return out


def descendants(procs, root):
    """Pids under root (root excluded), zombies excluded."""
    kids = {}
    for pid, s in procs.items():
        kids.setdefault(s[2], []).append(pid)
    out, stack = [], list(kids.get(root, ()))
    while stack:
        p = stack.pop()
        if procs[p][1] != b"Z":
            out.append(p)
        stack.extend(kids.get(p, ()))
    return out


def rollup(pid):
    """(pss_kb, anon_kb) from /proc/<pid>/smaps_rollup, or None."""
    data = read_bytes("/proc/%d/smaps_rollup" % pid)
    if data is None:
        return None
    pss = anon = 0
    for line in data.splitlines():
        if line.startswith(b"Pss:"):
            pss = int(line.split()[1])
        elif line.startswith(b"Anonymous:"):
            anon = int(line.split()[1])
    return pss, anon


def cg_int(d, name):
    data = read_bytes(os.path.join(d, name))
    try:
        return int(data.split()[0]) if data else None
    except ValueError:
        return None


def cg_stat(d):
    data = read_bytes(os.path.join(d, "memory.stat"))
    vals = {}
    if data:
        for line in data.splitlines():
            parts = line.split()
            if len(parts) == 2 and parts[1].isdigit():
                vals[parts[0]] = int(parts[1])
    return vals.get(b"anon"), vals.get(b"file")


def meminfo():
    data = read_bytes("/proc/meminfo") or b""
    v = {}
    for line in data.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[1].isdigit():
            v[parts[0].rstrip(b":")] = int(parts[1])
    used = v[b"MemTotal"] - v[b"MemAvailable"] if b"MemTotal" in v and b"MemAvailable" in v else None
    return used, v.get(b"Cached")


def tree_bytes(path):
    total = 0
    for top, dirs, files in os.walk(path, onerror=lambda e: None):
        for f in files:
            try:
                st = os.lstat(os.path.join(top, f))
            except OSError:
                continue
            if not stat.S_ISLNK(st.st_mode):
                total += st.st_size
    return total


def kb(v):
    return "-" if v is None else str(v)


def hi(old, new):
    """The high-water mark of old and new; None is "not sampled"."""
    return old if new is None else max(old or 0, new)


class Watch:
    def __init__(self, a):
        self.a = a
        self.me = os.getpid()
        self.cmd_pid = None
        self.cmd_status = None
        self.sig = None
        self.samples = 0
        self.peak = None       # pss: max tree PSS; cgroup: memory.peak at the end
        self.anon = None
        self.cache = None
        self.cache_end = None
        self.scratch = None
        self.pump = None
        self.scratch_dirs = set()
        self.env_seen = {}     # (pid, starttime, comm) -> scratch dir or None; non-empty environ reads only
        self.pump_seen = {}    # (pid, starttime) -> is the pump; decided (non-empty cmdline) verdicts only
        self.scratch_lock = threading.Lock()
        self.walker = None
        self.walk_stop = threading.Event()
        self.cg = a.cgroup_dir or (own_cgroup_dir() if a.mode == "cgroup" else None)
        self.series = None
        self.t0 = None
        self.t_end = None

    # -- reaping ------------------------------------------------------------
    def reap(self, *_):
        while True:
            try:
                pid, status = os.waitpid(-1, os.WNOHANG)
            except ChildProcessError:
                return
            except InterruptedError:
                continue
            if pid == 0:
                return
            if pid == self.cmd_pid and self.cmd_status is None:
                self.cmd_status = status
                self.t_end = time.monotonic()

    def on_signal(self, signum, _frame):
        if self.sig is None:
            self.sig = signum
        if self.cmd_pid and self.cmd_status is None:
            try:
                os.kill(self.cmd_pid, signal.SIGTERM)
            except OSError:
                pass

    # -- sampling -----------------------------------------------------------
    def sample(self, procs=None):
        if procs is None:
            procs = all_procs()
        desc = descendants(procs, self.me)
        tree = anon = filek = None
        pump = None
        if self.a.mode == "cgroup":
            cur = cg_int(self.cg, "memory.current")
            tree = cur // 1024 if cur is not None else None
            an, fi = cg_stat(self.cg)
            anon = an // 1024 if an is not None else None
            filek = fi // 1024 if fi is not None else None
            self.anon = hi(self.anon, anon)
            self.cache = hi(self.cache, filek)
        for pid in desc:
            comm = procs[pid][0]
            want_pump = comm.startswith(b"python") and self.is_pump(pid, procs[pid][3])
            if self.a.mode == "pss" or want_pump:
                r = rollup(pid)
                if r is None:
                    continue
                if self.a.mode == "pss":
                    tree = (tree or 0) + r[0]
                    anon = (anon or 0) + r[1]
                if want_pump:
                    pump = (pump or 0) + r[0]
        if self.a.mode == "pss":
            self.peak = hi(self.peak, tree)
            self.anon = hi(self.anon, anon)
        self.pump = hi(self.pump, pump)
        self.find_scratch(procs, desc)
        now = time.monotonic()
        self.samples += 1
        if self.series:
            used, cached = meminfo()
            self.series.write("%d %s %s %s %s %s %s\n" % (
                int((now - self.t0) * 1000), kb(tree), kb(anon), kb(filek), kb(pump), kb(used), kb(cached)))
            self.series.flush()

    def is_pump(self, pid, start):
        # A verdict is cached per (pid, starttime) once a non-empty cmdline is read;
        # exec keeps both, so a python that execs the pump after that read is missed.
        # An empty or unreadable cmdline decides nothing and is read again on the next
        # sample: inside execve the comm already names python while the cmdline still
        # reads empty (#1302), and an exiting process reads empty too.
        key = (pid, start)
        if key in self.pump_seen:
            return self.pump_seen[key]
        data = read_bytes("/proc/%d/cmdline" % pid)
        if not data:
            return False
        self.pump_seen[key] = any(arg.endswith(PUMP_SUFFIX) for arg in data.split(b"\0"))
        return self.pump_seen[key]

    def find_scratch(self, procs, desc):
        """Note each new descendant's BATS_RUN_TMPDIR; the walker thread sizes them."""
        live = set(desc)
        self.env_seen = {k: v for k, v in self.env_seen.items() if k[0] in live}
        self.pump_seen = {k: v for k, v in self.pump_seen.items() if k[0] in live}
        for pid in desc:
            comm, _, _, start = procs[pid]
            key = (pid, start, comm)
            if key in self.env_seen:
                continue
            data = read_bytes("/proc/%d/environ" % pid)
            found = None
            if data:
                for item in data.split(b"\0"):
                    if item.startswith(SCRATCH_KEY):
                        found = item[len(SCRATCH_KEY):]
                        break
            if data:   # an empty or unreadable environ (mid-exec, #1302) decides nothing
                self.env_seen[key] = found
            if found:
                with self.scratch_lock:
                    self.scratch_dirs.add(found)
        if self.scratch_dirs and self.walker is None:
            self.walker = threading.Thread(target=self.walk_scratch, daemon=True)
            self.walker.start()

    def walk_scratch(self):
        # Off the sampling loop: a run's tree can take seconds to walk (a mem-run inside
        # a suite inherits the whole suite's BATS_RUN_TMPDIR), and an inline walk would
        # stall sampling, reaping and the leftover deadline. One walk at most every 1 s.
        while not self.walk_stop.is_set():
            with self.scratch_lock:
                dirs = list(self.scratch_dirs)
            total = sum(tree_bytes(d) for d in dirs if os.path.isdir(d))
            with self.scratch_lock:
                self.scratch = max(self.scratch or 0, total // 1024)
            self.walk_stop.wait(1.0)

    # -- the run ------------------------------------------------------------
    def run(self):
        a = self.a
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) != 0:
            print("suite-timing watch: prctl(PR_SET_CHILD_SUBREAPER) failed: errno %d" % ctypes.get_errno(),
                  file=sys.stderr)
            return 2
        if a.series:
            self.series = open(a.series, "a")
            self.series.write("# series %s mode=%s interval_ms=%d\n" % (a.label, a.mode, a.interval_ms))
            self.series.flush()
        # A self-pipe wakes the sample wait at once when a child exits or a signal lands.
        self.wake_r, wake_w = os.pipe()
        os.set_blocking(self.wake_r, False)
        os.set_blocking(wake_w, False)
        signal.set_wakeup_fd(wake_w)
        signal.signal(signal.SIGCHLD, self.reap)
        for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(s, self.on_signal)
        interval = a.interval_ms / 1000.0
        # SIGCHLD stays blocked until the command's pid is recorded: a command that exits
        # at once must not be reaped (and its status dropped) before the watcher knows it.
        signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGCHLD})
        self.t0 = time.monotonic()
        pid = os.fork()
        if pid == 0:
            for s in (signal.SIGPIPE, signal.SIGXFSZ, signal.SIGCHLD, signal.SIGTERM, signal.SIGINT,
                      signal.SIGHUP):
                signal.signal(s, signal.SIG_DFL)
            signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGCHLD})
            try:
                os.execvp(a.cmd[0], a.cmd)
            except FileNotFoundError:
                os.write(2, ("suite-timing watch: %s: not found\n" % a.cmd[0]).encode())
                os._exit(127)
            except OSError as e:
                os.write(2, ("suite-timing watch: %s: %s\n" % (a.cmd[0], e.strerror)).encode())
                os._exit(126)
        self.cmd_pid = pid
        signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGCHLD})
        self.reap()
        next_sample = time.monotonic()
        while self.cmd_status is None:
            if time.monotonic() >= next_sample:
                self.sample()
                next_sample = time.monotonic() + interval
            self.wait_wake(next_sample - time.monotonic())
            self.reap()
        wall_ms = int((self.t_end - self.t0) * 1000)
        left = self.end_leftovers(interval)
        self.sample()
        if a.mode == "cgroup":
            p = cg_int(self.cg, "memory.peak")
            self.peak = p // 1024 if p is not None else None
            fi = cg_stat(self.cg)[1]
            self.cache_end = fi // 1024 if fi is not None else None
        st = self.cmd_status
        if os.WIFSIGNALED(st):
            rc = 128 + os.WTERMSIG(st)
        else:
            rc = os.WEXITSTATUS(st)
        self.walk_stop.set()   # a walk in flight is abandoned: scratch keeps the last finished one
        with self.scratch_lock:
            scratch = self.scratch
        self_kb = None
        for line in (read_bytes("/proc/self/status") or b"").splitlines():
            if line.startswith(b"VmHWM:"):
                self_kb = int(line.split()[1])
        rec = "%s %d %d %s %s %s %s %s %s %s %d %d %s\n" % (
            a.label, rc, wall_ms, a.mode, kb(self.peak), kb(self.anon),
            kb(self.cache), kb(self.cache_end),
            kb(scratch), kb(self.pump), left, self.samples, kb(self_kb))
        with open(a.record, "a") as f:
            f.write(rec)
        if self.series:
            self.series.close()
        if self.sig is not None:
            return 128 + self.sig
        return rc

    def wait_wake(self, timeout):
        """Sleep up to timeout seconds, waking early on any signal (the self-pipe)."""
        if timeout > 0:
            try:
                select.select([self.wake_r], [], [], timeout)
            except InterruptedError:
                pass
        try:
            while os.read(self.wake_r, 512):
                pass
        except (BlockingIOError, InterruptedError):
            pass

    def end_leftovers(self, interval):
        """Wait for the leftovers up to one deadline, then TERM, 1 s, KILL. Returns the count."""
        a = self.a
        t_exit = self.t_end
        cap_ms = a.leftover_secs * 1000
        # A watcher told to stop ends the leftovers at once.
        deadline = t_exit + (0 if self.sig is not None else a.leftover_secs)
        tick = min(interval, 0.02)
        seen = {}   # (pid, starttime) -> last comm, for leftovers not yet given a line
        lines = []

        def roots():
            procs = all_procs()
            out = {}
            for pid, s in procs.items():
                if s[2] == self.me and s[1] != b"Z":
                    out[(pid, s[3])] = s[0]
            return procs, out

        def note_dead(alive):
            now = time.monotonic()
            for key in [k for k in seen if k not in alive]:
                lines.append((seen.pop(key), "%d" % int((now - t_exit) * 1000), "exited"))

        last_sample = time.monotonic()
        while True:
            self.reap()
            procs, alive = roots()
            seen.update(alive)
            note_dead(alive)
            if not alive or time.monotonic() >= deadline:
                break
            if time.monotonic() - last_sample >= interval:
                self.sample(procs)
                last_sample = time.monotonic()
            time.sleep(tick)
        if alive:
            procs = all_procs()
            for key in alive:
                lines.append((seen[key], ">=%d" % cap_ms, "killed"))
            self.signal_all(self.live_tree(procs), signal.SIGTERM)
            self.signal_all(self.wait_gone(1.0), signal.SIGKILL)
            self.wait_gone(1.0)
            self.reap()
        if a.leftovers:
            with open(a.leftovers, "a") as f:
                for comm, outlived, how in lines:
                    name = comm.decode("utf-8", "replace").replace(" ", "_") or "?"
                    f.write("%s %s %s %s\n" % (a.label, name, outlived, how))
        return len(lines)

    def live_tree(self, procs):
        return [(pid, procs[pid][3]) for pid in descendants(procs, self.me)]

    def wait_gone(self, secs):
        """Reap until the tree is empty or secs pass; returns what is still alive."""
        end = time.monotonic() + secs
        while True:
            self.reap()
            victims = self.live_tree(all_procs())
            if not victims or time.monotonic() >= end:
                return victims
            time.sleep(0.02)

    @staticmethod
    def signal_all(victims, sig):
        for pid, start in victims:
            s = stat_of(pid)
            if s is None or s[3] != start or s[1] == b"Z":
                continue
            try:
                os.kill(pid, sig)
            except OSError:
                pass


def main(argv):
    if argv == ["--probe"]:
        return probe()
    p = argparse.ArgumentParser(prog="_suite_timing_watch.py")
    p.add_argument("--record", required=True)
    p.add_argument("--label", required=True)
    p.add_argument("--mode", required=True, choices=("cgroup", "pss"))
    p.add_argument("--interval-ms", type=int, required=True)
    p.add_argument("--leftover-secs", type=int, required=True)
    p.add_argument("--leftovers")
    p.add_argument("--series")
    p.add_argument("--cgroup-dir")
    if "--" not in argv:
        p.error("needs -- <cmd>...")
    i = argv.index("--")
    a = p.parse_args(argv[:i])
    a.cmd = argv[i + 1:]
    if not a.cmd:
        p.error("needs a command after --")
    if a.interval_ms < 1 or a.leftover_secs < 0:
        p.error("bad interval or leftover cap")
    w = Watch(a)
    if a.mode == "cgroup" and w.cg is None:
        print("suite-timing watch: no cgroup dir for mode cgroup", file=sys.stderr)
        return 2
    return w.run()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
