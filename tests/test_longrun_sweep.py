"""Tests for #973's sweep rules that no real process can be timed to meet:
scripts/lib/_longrun_sweep.py with its scan, its signals or its /proc reads
replaced. The processes are real. tests/longrun-sweep.bats covers the rest.
"""
import builtins
import errno
import importlib.util
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest

pytestmark = pytest.mark.skipif(not sys.platform.startswith("linux"),
                                reason="the sweeper reads /proc")

SWEEPER = Path(__file__).resolve().parent.parent / "scripts" / "lib" / "_longrun_sweep.py"
SESSION = "0f8fad5b-d9cb-469f-a165-70867728950e"
RUN = "1700000000-4242"
TOKEN = "tok-973"
REAL_KILL = os.kill            # the tests replace os.kill, which Popen.kill uses too


@pytest.fixture
def mod():
    spec = importlib.util.spec_from_file_location("longrun_sweep", str(SWEEPER))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


@pytest.fixture
def carrier(mod):
    """(process, its start time): a live process that lists TOKEN."""
    env = dict(os.environ, DEVAGENT_RUN_TOKEN=TOKEN)
    p = subprocess.Popen(["sleep", "120"], env=env)
    try:
        end = time.monotonic() + 60
        while mod.tokens_of(p.pid) != [TOKEN.encode()]:      # not yet through its exec
            assert p.poll() is None, "the carrier ended early"
            assert time.monotonic() < end, "the carrier's environment does not show its token"
            time.sleep(0.01)
        yield p, mod.stat_of(p.pid)[0]
    finally:
        if p.poll() is None:
            REAL_KILL(p.pid, signal.SIGKILL)
        p.wait()


@pytest.fixture
def sent(mod, monkeypatch):
    """The signals a sweep sends, recorded and not delivered."""
    calls = []
    monkeypatch.setattr(mod.os, "kill", lambda pid, sig: calls.append((pid, sig)))
    return calls


def entry(mod, tmp_path, process=None, wrapper=(1, 1)):
    """An entry of a dead wrapper, unless changed."""
    directory = tmp_path / SESSION
    directory.mkdir(exist_ok=True)
    lines = ["v1", "session=" + SESSION, "project=p", "issue=Issue-1", "run=" + RUN,
             "token=" + TOKEN, "boot=" + mod.boot_id(), "wrapper_pid=%d" % wrapper[0],
             "wrapper_start=%d" % wrapper[1], "cmd=sleep 120"]
    if process:
        lines += ["run_pid=%d" % process[0], "run_start=%d" % process[1]]
    path = directory / ("run." + RUN)
    path.write_text("\n".join(lines) + "\n", encoding="ascii")
    return mod.parse_entry(str(path))


def sweep(mod, monkeypatch, e, scans, grace=40, bound=120):
    """Sweep one entry; scans(n) gives what the n-th scan, from 1, finds."""
    count = [0]

    def scan(_self):
        count[0] += 1
        return {TOKEN: dict(scans(count[0]))}, False

    monkeypatch.setattr(mod.Scanner, "scan", scan)
    clock = mod.Clock({"grace": grace, "bound": bound, "fast_grace": 1, "fast_bound": 1})
    clock.request("normal")
    results, _ = mod.sweep([e], clock, False)
    return results[0]


def test_a_carrier_that_still_matches_is_signalled(mod, monkeypatch, tmp_path, carrier, sent):
    """The control of the two tests below."""
    p, start = carrier
    sweep(mod, monkeypatch, entry(mod, tmp_path), lambda _n: {p.pid: start})
    assert (p.pid, signal.SIGTERM) in sent and (p.pid, signal.SIGKILL) in sent


def test_a_pid_that_became_another_process_since_the_scan_is_not_signalled(
        mod, monkeypatch, tmp_path, carrier, sent):
    p, start = carrier
    sweep(mod, monkeypatch, entry(mod, tmp_path), lambda _n: {p.pid: start + 1})
    assert sent == []


def test_a_process_that_no_longer_lists_the_token_is_not_signalled(
        mod, monkeypatch, tmp_path, carrier, sent):
    p, start = carrier
    monkeypatch.setattr(mod, "tokens_of", lambda _pid: [TOKEN.encode() + b"x"])
    sweep(mod, monkeypatch, entry(mod, tmp_path), lambda _n: {p.pid: start})
    assert sent == []


def test_one_clean_scan_does_not_close_an_entry(mod, monkeypatch, tmp_path, carrier, sent):
    """A process that forks while /proc is being listed can hide from one scan."""
    p, start = carrier
    sweep(mod, monkeypatch, entry(mod, tmp_path),
          lambda n: {p.pid: start} if n == 2 else {}, grace=2000, bound=2000)
    assert sent == [(p.pid, signal.SIGTERM)]


def test_a_killed_run_process_that_takes_long_to_end_is_not_a_survivor(
        mod, monkeypatch, tmp_path, carrier):
    """A large process shows an empty environment while the kernel frees it."""
    p, start = carrier
    e = entry(mod, tmp_path, process=(p.pid, start))
    monkeypatch.setattr(mod, "TOKENLESS_SECS", 0.0)
    killed_at = []
    monkeypatch.setattr(mod.os, "kill", lambda _pid, sig: sig == signal.SIGKILL and killed_at.append(1))
    after = [0]

    def scans(_n):
        if not killed_at:
            return {p.pid: start}
        after[0] += 1
        if after[0] == 6:          # only now does it end
            REAL_KILL(p.pid, signal.SIGKILL)
            p.wait()
        return {}

    res = sweep(mod, monkeypatch, e, scans, bound=20000)
    assert after[0] >= 6
    assert (res.outcome, res.left) == ("killed", [])
    assert not os.path.exists(e.path)


def test_a_live_run_process_that_was_never_signalled_is_a_survivor(
        mod, monkeypatch, tmp_path, carrier, sent):
    p, start = carrier
    e = entry(mod, tmp_path, process=(p.pid, start))
    monkeypatch.setattr(mod, "TOKENLESS_SECS", 0.0)
    res = sweep(mod, monkeypatch, e, lambda _n: {}, bound=20000)
    assert (res.outcome, res.left, sent) == ("survived", [p.pid], [])
    assert os.path.exists(e.path)


def fail_reads_of(monkeypatch, path, code):
    real = builtins.open

    def fake(name, *args, **kwargs):
        if name == path:
            raise OSError(code, os.strerror(code))
        return real(name, *args, **kwargs)

    monkeypatch.setattr(builtins, "open", fake)


def test_a_carrier_whose_stat_cannot_be_read_is_not_signalled_and_survives(
        mod, monkeypatch, tmp_path, carrier, sent):
    """The scan is the real one: it finds the token and no start time."""
    p, _start = carrier
    e = entry(mod, tmp_path)
    fail_reads_of(monkeypatch, "/proc/%d/stat" % p.pid, errno.EMFILE)
    clock = mod.Clock({"grace": 40, "bound": 120, "fast_grace": 1, "fast_bound": 1})
    clock.request("normal")
    results, timed_out = mod.sweep([e], clock, False)
    assert sent == [] and timed_out
    assert (results[0].outcome, results[0].left) == ("survived", [p.pid])
    assert os.path.exists(e.path)


def test_a_wrapper_whose_stat_cannot_be_read_is_not_an_orphan(
        mod, monkeypatch, tmp_path, carrier, sent, capsys):
    """Else its healthy run would be ended."""
    p, start = carrier
    e = entry(mod, tmp_path, process=(p.pid, start), wrapper=(p.pid, start))
    fail_reads_of(monkeypatch, "/proc/%d/stat" % p.pid, errno.EMFILE)
    assert mod.main(["start", os.path.dirname(e.path), SESSION]) == 0
    assert capsys.readouterr().out == "top\n"
    assert sent == [] and os.path.exists(e.path)


def test_an_unreadable_boot_id_makes_no_orphan(mod, monkeypatch, tmp_path, carrier, sent, capsys):
    p, start = carrier
    e = entry(mod, tmp_path, process=(p.pid, start), wrapper=(p.pid, start))
    mod._boot = None
    fail_reads_of(monkeypatch, "/proc/sys/kernel/random/boot_id", errno.ENOMEM)
    assert mod.main(["start", os.path.dirname(e.path), SESSION]) == 0
    assert capsys.readouterr().out == "top\n"
    assert sent == [] and os.path.exists(e.path)


def test_a_sweep_that_cannot_read_its_own_ancestors_signals_nothing(
        mod, monkeypatch, tmp_path, carrier, sent):
    e = entry(mod, tmp_path)
    fail_reads_of(monkeypatch, "/proc/%d/stat" % os.getppid(), errno.EMFILE)
    with pytest.raises(OSError):
        mod.main(["fire", os.path.dirname(e.path), SESSION, "p", "Issue-1"])
    assert sent == []
