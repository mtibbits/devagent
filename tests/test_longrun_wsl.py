"""scripts/lib/_longrun_wsl.py (#974): the Windows side of the run sweeper, with
wsl.exe and the process list replaced. Runs on Linux and on Windows.
tests/longrun-wsl.bats drives the same code through its command line.
"""
import importlib.util
import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

LIB = Path(__file__).resolve().parent.parent / "scripts" / "lib"
SESSION = "0f8fad5b-d9cb-469f-a165-70867728950e"
GONE = (999999, 1)


@pytest.fixture
def core(monkeypatch):
    spec = importlib.util.spec_from_file_location("longrun_sweep_974", str(LIB / "_longrun_sweep.py"))
    m = importlib.util.module_from_spec(spec)
    monkeypatch.setitem(sys.modules, "longrun_sweep_974", m)
    spec.loader.exec_module(m)
    monkeypatch.setattr(m, "HOST", "gitbash")
    monkeypatch.delitem(sys.modules, "_longrun_wsl", raising=False)
    return m


@pytest.fixture
def wsl(core, monkeypatch):
    m = core.wsl_side()
    monkeypatch.setattr(m, "installed", lambda _ctx: True)
    monkeypatch.setattr(m, "wsl_argv", lambda _ctx: ["wsl.exe"])
    monkeypatch.setattr(m, "snapshot", dict)          # nothing is running
    return m


def answer(tokens, state="gone", uid=0, end=True, pid=4242):
    lines = ["scan\t1\t%d" % uid]
    if state != "gone":
        lines += ["proc\t%s\t%d\t99\t0\t%s\tsleep"
                  % (t, pid, "ended" if state == "killed" else "survived") for t in tokens]
    lines += ["done\t%s\t%s" % (t, state) for t in tokens]
    return ("\n".join(lines + (["end\t7"] if end else [])) + "\n").encode()


class Fake:
    """wsl.exe: a listing, and an answer per distro (by lower-cased name)."""

    def __init__(self, listing=b"", rc=0, **distros):
        self.listing, self.rc, self.distros = listing, rc, distros
        self.calls = []

    def __call__(self, argv, stdin_path, timeout, env):
        self.calls.append((argv, env, timeout))
        if "--list" in argv:
            return self.rc, self.listing
        name = argv[argv.index("-d") + 1].lower().replace("-", "_").replace(".", "_")
        tokens = argv[argv.index("--") + 1:]
        do = self.distros[name]
        if callable(do):
            return do(tokens, "-u" in argv)
        return 0, answer(tokens, do)

    def scans(self):
        return [a for a, _e, _t in self.calls if "--list" not in a]

    def asked(self):
        return [a[a.index("-d") + 1] for a in self.scans()]


@pytest.fixture
def use(wsl, monkeypatch):
    def install(*args, **kwargs):
        fake = Fake(*args, **kwargs)
        monkeypatch.setattr(wsl, "run", fake)
        return fake
    return install


@pytest.fixture
def make(core, tmp_path):
    """make(n, key=value...) writes and parses entry n; None leaves a key out."""
    directory = tmp_path / SESSION
    directory.mkdir()

    def entry(n=1, process=None, **change):
        run = "1700000000-%d" % n
        fields = dict(session=SESSION, project="p", issue="Issue-1", run=run, token="tok-%d" % n,
                      host="gitbash", wsl="present", wrapper_pid=GONE[0], wrapper_start=GONE[1],
                      cmd="sleep 1")
        fields.update(change)
        path = directory / ("run." + run)
        path.write_bytes(("v1\n" + "".join("%s=%s\n" % (k, v) for k, v in fields.items()
                                           if v is not None)).encode())
        if process:
            (directory / ("proc." + run)).write_bytes(b"%d %d\n" % process)
        return core.parse_entry(str(path))
    return entry


@pytest.fixture
def ctx(wsl, tmp_path):
    config = tmp_path / "config.toml"

    def build(exclude=None, **opts):
        if exclude is not None:
            config.write_text("[defaults]\nwatchdog_wsl_exclude = %s\n" % exclude, encoding="utf-8")
        base = dict(grace=2000, bound=6000, fast_grace=250, fast_bound=700, kill_fails=False,
                    config=str(config), wsl_bound=None, stub=None, lxss=None, guard_idle=False)
        base.update(opts)
        return base
    return build


def clear(wsl, ctx, *entries, mode="normal"):
    parts = wsl.clear(ctx, list(entries), mode)
    return parts if len(entries) > 1 else parts[entries[0].token]


# ---------------------------------------------------------------- the listing


def test_an_entry_made_without_wsl_is_gone_and_nothing_is_run(wsl, use, ctx, make):
    fake = use(b"Ubuntu\n", ubuntu="survived")
    part = clear(wsl, ctx(), make(wsl="absent"))
    assert (part.outcome, part.notes, fake.calls) == ("gone", ["no-wsl"], [])


def test_no_wsl_exe_is_gone(wsl, use, ctx, make, monkeypatch):
    fake = use()
    monkeypatch.setattr(wsl, "wsl_argv", lambda _ctx: None)
    part = clear(wsl, ctx(), make())
    assert (part.outcome, part.notes, fake.calls) == ("gone", ["no-wsl"], [])


def test_an_empty_listing_is_gone_and_starts_no_distro(wsl, use, ctx, make):
    fake = use(b"")
    part = clear(wsl, ctx(), make())
    assert (part.outcome, part.notes, fake.scans()) == ("gone", [], [])


@pytest.mark.parametrize("rc, raw, note", [
    (None, b"", "list-timeout"),
    (1, b"Ubuntu\r\n", "list-failed"),
    (0, b"\xff\xfeU\x00b", "list-unparseable"),
    (0, b"Ubuntu\xff\r\n", "list-unparseable"),
])
def test_a_listing_that_gives_no_answer_is_a_survivor(wsl, use, ctx, make, rc, raw, note):
    fake = use(raw, rc, ubuntu="gone")
    part = clear(wsl, ctx(), make())
    assert (part.outcome, part.notes, fake.scans()) == ("survived", [note], [])


def test_a_bad_name_is_a_survivor_and_is_never_passed_on(wsl, use, ctx, make):
    fake = use(b"-u\r\nUbuntu\r\nMy Distro\r\n", ubuntu="gone")
    part = clear(wsl, ctx(), make())
    assert part.outcome == "survived" and part.notes == ["bad-name"]
    assert fake.asked() == ["Ubuntu"]


def test_crlf_lines_are_read(wsl, use, ctx, make):
    fake = use(b"Ubuntu-22.04\r\nDebian\r\n", ubuntu_22_04="gone", debian="killed")
    assert clear(wsl, ctx(), make()).outcome == "killed"
    assert fake.asked() == ["Ubuntu-22.04", "Debian"]


@pytest.mark.parametrize("bom", [b"", b"\xff\xfe"])
def test_a_utf16_listing_is_decoded(wsl, use, ctx, make, bom):
    fake = use(bom + "Ubuntu-22.04\r\n".encode("utf-16-le"), ubuntu_22_04="gone")
    assert clear(wsl, ctx(), make()).outcome == "gone"
    assert fake.asked() == ["Ubuntu-22.04"]


# ---------------------------------------------------------------- the exclusion list


def test_an_excluded_name_is_not_scanned_even_when_it_fails_validation(wsl, use, ctx, make):
    fake = use(b"docker desktop\r\nUbuntu\r\n", ubuntu="gone")
    part = clear(wsl, ctx(exclude='["Docker Desktop"]'), make())
    assert (part.outcome, part.notes) == ("gone", ["excluded=1"])
    assert fake.asked() == ["Ubuntu"]


@pytest.mark.parametrize("value", ['"Ubuntu"', "[1]", "[", "{ a = 1 }"])
def test_an_unreadable_exclusion_list_scans_nothing_and_survives(wsl, use, ctx, make, value):
    fake = use(b"Ubuntu\n", ubuntu="gone")
    part = clear(wsl, ctx(exclude=value), make())
    assert (part.outcome, part.notes, fake.scans()) == ("survived", ["exclude-unreadable"], [])


@pytest.mark.parametrize("rc", [0, 1, None])
def test_a_star_in_the_list_turns_the_scan_off_and_calls_nothing(wsl, use, ctx, make, rc):
    fake = use(b"Ubuntu\n", rc, ubuntu="survived")
    part = clear(wsl, ctx(exclude='["Debian", "*"]'), make())
    assert (part.outcome, part.notes, fake.calls) == ("gone", ["off"], [])


def test_an_unreadable_list_matters_only_when_a_distro_runs(wsl, use, ctx, make):
    use(b"")
    assert clear(wsl, ctx(exclude="["), make()).outcome == "gone"


def test_no_config_file_is_an_empty_list(wsl, use, ctx, make):
    fake = use(b"Ubuntu\n", ubuntu="gone")
    assert clear(wsl, ctx(), make()).outcome == "gone"
    assert fake.asked() == ["Ubuntu"]


def test_names_match_in_any_ascii_case_and_only_ascii(wsl):
    assert wsl.fold("Ubuntu-22.04") == wsl.fold("uBUNTU-22.04")
    assert wsl.fold("\u212aali") != wsl.fold("kali")       # KELVIN SIGN: str.lower folds it to k


# ---------------------------------------------------------------- the scan


def test_the_hint_is_scanned_first(wsl, use, ctx, make):
    fake = use(b"Debian\nUbuntu-22.04\n", debian="gone", ubuntu_22_04="gone")
    clear(wsl, ctx(), make(wsl_distro="ubuntu-22.04"))
    assert fake.asked() == ["Ubuntu-22.04", "Debian"]


def test_root_refused_falls_back_and_flags_noroot(wsl, use, ctx, make):
    fake = use(b"Ubuntu\n", ubuntu=lambda t, root: (1, b"") if root else (0, answer(t, "killed", 1000)))
    part = clear(wsl, ctx(), make())
    assert (part.outcome, part.notes) == ("killed", ["noroot=Ubuntu"])
    assert ["-u" in a for a in fake.scans()] == [True, False]


def test_neither_root_nor_the_default_user_is_a_survivor(wsl, use, ctx, make):
    use(b"Ubuntu\nDebian\n", ubuntu=lambda _t, _r: (1, b"boom"), debian="killed")
    part = clear(wsl, ctx(), make())
    assert (part.outcome, part.notes) == ("survived", ["failed=Ubuntu"])
    assert [p.state for p in part.procs] == ["ended"]       # the other distro was swept


@pytest.mark.parametrize("spoil", [
    lambda t: answer(t, "gone", end=False),
    lambda t: answer(t, "gone").partition(b"\n")[2],
    lambda t: answer(t, "gone").replace(b"done\t", b"dune\t"),
    lambda t: answer(t + t, "gone"),
    lambda t: answer(["other"], "gone"),
    lambda t: answer(t, "killed").replace(b"\tended\t", b"\tlost\t"),
    lambda _t: b"",
])
def test_an_answer_that_breaks_its_form_is_a_failure(wsl, use, ctx, make, spoil):
    use(b"Ubuntu\n", ubuntu=lambda t, _root: (0, spoil(t)))
    part = clear(wsl, ctx(), make())
    assert (part.outcome, part.notes) == ("survived", ["failed=Ubuntu"])


@pytest.mark.parametrize("code, raw, note", [
    (None, lambda t: answer(t, "gone"), "timeout=Ubuntu"),             # this side's timer
    (124, lambda _t: b"", "timeout=Ubuntu"),                           # timeout(1)'s TERM
    (137, lambda t: answer(t, "gone", end=False), "timeout=Ubuntu"),   # and its KILL
    (1, lambda t: answer(t, "gone", end=False), "failed=Ubuntu"),      # it broke off
])
def test_an_answer_that_root_began_is_not_asked_of_another_user(wsl, use, ctx, make, code, raw, note):
    """The default user sees no root process, so its "gone" would be false."""
    fake = use(b"Ubuntu\n", ubuntu=lambda t, root: (code, raw(t)) if root else (0, answer(t, "gone", 1000)))
    part = clear(wsl, ctx(), make())
    assert (part.outcome, part.notes) == ("survived", [note])
    assert ["-u" in a for a in fake.scans()] == [True]


def test_a_distro_that_failed_is_not_asked_for_the_other_tokens(wsl, use, ctx, make):
    fake = use(b"Ubuntu\nDebian\n", ubuntu=lambda _t, _r: (None, b""), debian="gone")
    parts = clear(wsl, ctx(), *[make(n) for n in range(1, 131)])
    assert fake.asked() == ["Ubuntu"] + ["Debian"] * 3
    assert {(p.outcome, tuple(p.notes)) for p in parts.values()} == {("survived", ("timeout=Ubuntu",))}


def test_a_token_that_looks_like_an_option_is_passed_as_a_token(wsl, use, ctx, make):
    fake = use(b"Ubuntu\n", ubuntu="gone")
    assert clear(wsl, ctx(), make(token="--test-kill-fails")).outcome == "gone"
    words = fake.scans()[0]
    assert words[words.index("--"):] == ["--", "--test-kill-fails"]


def test_a_distro_past_the_deadline_is_late(wsl, use, ctx, make, monkeypatch):
    now = [100.0]
    monkeypatch.setattr(wsl.time, "monotonic", lambda: now[0])

    def slow(tokens, _root):
        now[0] += 14
        return 0, answer(tokens, "gone")
    fake = use(b"Ubuntu\nDebian\n", ubuntu=slow, debian="gone")
    part = clear(wsl, ctx(), make())
    assert (part.outcome, part.notes) == ("survived", ["late=Debian"])
    assert fake.asked() == ["Ubuntu"]


def test_a_process_left_in_the_distro_is_a_survivor(wsl, use, ctx, make):
    use(b"Ubuntu\n", ubuntu="survived")
    part = clear(wsl, ctx(), make())
    assert part.outcome == "survived"
    assert [(p.distro, p.pid, p.start, p.state, p.comm) for p in part.procs] == [
        ("Ubuntu", 4242, 99, "survived", "sleep")]


def test_own_calls_carry_no_token_and_no_wslenv_name(wsl, use, ctx, make, monkeypatch):
    monkeypatch.setenv("DEVAGENT_RUN_TOKEN", "tok-1")
    monkeypatch.setenv("WSLENV", "FOO/p:DEVAGENT_RUN_TOKEN:DEVAGENT_RUN_TOKEN/w:BAR")
    fake = use(b"Ubuntu\n", ubuntu="gone")
    clear(wsl, ctx(), make())
    assert len(fake.calls) == 2
    for _argv, env, _timeout in fake.calls:
        assert "DEVAGENT_RUN_TOKEN" not in env
        assert (env["WSLENV"], env["WSL_UTF8"]) == ("FOO/p:BAR", "1")


def test_65_tokens_go_in_two_calls_newest_first(wsl, use, ctx, make):
    fake = use(b"Ubuntu\n", ubuntu="gone")
    entries = [make(n) for n in range(1, 66)]
    parts = clear(wsl, ctx(), *entries)
    assert len(parts) == 65 and {p.outcome for p in parts.values()} == {"gone"}
    first, second = ([w for w in a if w.startswith("tok-")] for a in fake.scans())
    assert (len(first), first[0], second) == (64, "tok-65", ["tok-1"])


def test_every_call_is_bounded(wsl, use, ctx, make):
    fake = use(b"Ubuntu\n", ubuntu="gone")
    clear(wsl, ctx(), make())
    clear(wsl, ctx(), make(2), mode="fast")
    assert [t for _a, _e, t in fake.calls][0] <= 5
    normal, fast = fake.scans()
    assert normal[normal.index("-e"):][:5] == ["-e", "timeout", "-k", "1", "8"]
    assert fast[fast.index("-e"):][:5] == ["-e", "timeout", "-k", "1", "3"]
    assert normal[normal.index("--grace-ms") + 1] == "2000"
    assert fast[fast.index("--grace-ms") + 1] == "250"


# ---------------------------------------------------------------- identity


def test_a_failed_snapshot_may_live(wsl, make, monkeypatch):
    monkeypatch.setattr(wsl, "snapshot", lambda: None)
    e = make(process=(77, 5))
    assert e.wrapper_live() and e.process_live()


def test_a_reused_pid_is_gone(wsl, make, monkeypatch):
    """Also a protected process that took the number: the list shows its time."""
    monkeypatch.setattr(wsl, "snapshot", lambda: {GONE[0]: 2, 77: 5})
    e = make(process=(77, 5))
    assert not e.wrapper_live() and e.process_live()


@pytest.mark.parametrize("raw", [b"", b"77\n", b"77 5 9\n", b"x y\n"])
def test_a_process_record_that_cannot_be_read_may_live(core, make, raw):
    e = make()
    Path(e.path).with_name("proc." + e.run).write_bytes(raw)
    assert core.parse_entry(e.path).process_live()


def test_the_snapshot_holds_this_process_and_not_an_ended_one(core):
    m = core.wsl_side()
    mine = m.snapshot()[os.getpid()]
    child = subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(60)"])
    try:
        started = m.snapshot()[child.pid]
        assert started >= mine
    finally:
        child.kill()
        child.wait()
    assert child.pid not in m.snapshot()      # its handle is still held here


@pytest.mark.skipif(os.name != "nt", reason="reads the Windows process list")
def test_a_snapshot_that_misreads_this_process_has_failed(core, monkeypatch):
    m = core.wsl_side()
    monkeypatch.setattr(m, "own_creation", lambda: 1)
    assert m.snapshot() is None


# ---------------------------------------------------------------- the verbs


def verb(core, capfdbinary, *argv):
    code = core.main([str(a) for a in argv])
    sys.stdout.flush()
    out = capfdbinary.readouterr().out.decode()
    return code, [line.split("\t") for line in out.replace("\r\n", "\n").splitlines()]


def files(entry):
    return sorted(p.name for p in Path(entry.path).parent.iterdir())


CONFIG = ("--config", "no-such-config.toml")


def test_exit_normal_removes_a_clean_entry(core, wsl, use, make, capfdbinary):
    e = make(process=(77, 5))
    for name in ("wsl.", "exec.", "pid."):
        Path(e.path).with_name(name + e.run).write_text("x")
    use(b"")
    assert verb(core, capfdbinary, "exit", e.path, "--now", "normal", *CONFIG) == (0, [])
    assert files(e) == []


def test_exit_leaves_the_wrapper_its_message(core, wsl, use, make, capfdbinary):
    e = make()
    use(b"Ubuntu\n", ubuntu="killed")
    assert verb(core, capfdbinary, "exit", e.path, "--now", "normal", *CONFIG)[0] == 3
    assert files(e) == ["left." + e.run]
    assert Path(e.path).with_name("left." + e.run).read_bytes() == b"ended Ubuntu:4242 sleep\n"


def test_exit_with_a_survivor_keeps_the_entry_and_says_why(core, wsl, use, make, capfdbinary):
    e = make()
    use(b"Ubuntu\n", ubuntu=lambda _t, _r: (1, b""))
    assert verb(core, capfdbinary, "exit", e.path, "--now", "normal", *CONFIG)[0] == 4
    assert files(e) == ["left." + e.run, "run." + e.run, "wsl." + e.run]
    assert Path(e.path).with_name("left." + e.run).read_bytes() == b"note scan failed in Ubuntu (it needs python3 and timeout there; watchdog_wsl_exclude leaves a distro out)\n"


def test_exit_fast_keeps_the_entry_while_its_command_may_live(core, wsl, use, make, capfdbinary, monkeypatch):
    use(b"")
    monkeypatch.setattr(wsl, "snapshot", lambda: {77: 5})
    live, ended = make(1, process=(77, 5)), make(2, process=(78, 5))
    assert verb(core, capfdbinary, "exit", live.path, "--now", "fast", *CONFIG)[0] == 0
    assert verb(core, capfdbinary, "exit", ended.path, "--now", "fast", *CONFIG)[0] == 0
    assert files(live) == ["proc." + live.run, "run." + live.run]


def test_exit_says_nothing_of_a_scan_that_is_off(core, wsl, use, ctx, make, capfdbinary):
    e = make()
    use(b"Ubuntu\n", ubuntu="survived")
    config = ctx(exclude='["*"]')["config"]
    assert verb(core, capfdbinary, "exit", e.path, "--now", "normal", "--config", config) == (0, [])
    assert files(e) == []


def test_a_distro_that_gave_no_answer_in_time_is_recorded(core, wsl, use, make, capfdbinary):
    e = make()
    use(b"Ubuntu\n", ubuntu=lambda _t, _r: (124, b""))
    assert verb(core, capfdbinary, "exit", e.path, "--now", "normal", *CONFIG)[0] == 4
    assert Path(e.path).with_name("wsl." + e.run).read_bytes() == b"timeout=Ubuntu\n"
    assert Path(e.path).with_name("left." + e.run).read_bytes() == b"note Ubuntu did not answer in time\n"


@pytest.mark.parametrize("words", [["start"], ["fire"], ["prunable"]])
def test_a_check_of_many_kept_entries_reads_the_process_list_no_more_often(
        core, wsl, use, make, capfdbinary, monkeypatch, words):
    """Every wrapped command checks them, and one list costs some 10 ms."""
    looks = []
    monkeypatch.setattr(wsl, "snapshot", lambda: looks.append(1) or {})
    use(b"Ubuntu\n", ubuntu="survived")
    directory = os.path.dirname(make(1).path)
    rest = {"start": [SESSION, *CONFIG], "fire": [SESSION, "p", "Issue-1", *CONFIG], "prunable": []}
    counts = []
    for last in (1, 30):
        for n in range(1, last + 1):
            make(n)
        del looks[:]
        assert verb(core, capfdbinary, words[0], directory, *rest[words[0]])[0] == 0
        counts.append(len(looks))
    assert counts[0] == counts[1] > 0


def test_many_ended_runs_share_one_wait_for_their_commands(core, wsl, use, make, capfdbinary, monkeypatch):
    monkeypatch.setattr(wsl, "SETTLE_SECS", 0.3)
    monkeypatch.setattr(wsl, "snapshot", lambda: {77: 5})
    use(b"Ubuntu\n", ubuntu="killed")
    e = [make(n, process=(77, 5)) for n in range(1, 21)][0]
    began = time.monotonic()
    verb(core, capfdbinary, "start", os.path.dirname(e.path), SESSION, *CONFIG)
    assert time.monotonic() - began < 3        # 20 waits one after the other take 6
    assert os.path.exists(e.path)              # its command may live


def test_a_list_older_than_the_entry_is_not_used(core, wsl, make, monkeypatch):
    """It would show a wrapper that began since as gone, and its run would be ended."""
    monkeypatch.setattr(wsl, "snapshot", dict)
    assert not make(1).wrapper_live()
    monkeypatch.setattr(wsl, "snapshot", lambda: {50: 5})
    assert make(2, wrapper_pid=50, wrapper_start=5).wrapper_live()


def test_the_first_seen_process_is_recorded_once(core, wsl, use, make, capfdbinary):
    e = make()
    seen = Path(e.path).with_name("wsl." + e.run)
    for pid in (4242, 5555):
        use(b"Ubuntu\n", ubuntu=lambda t, _r, pid=pid: (0, answer(t, "survived", pid=pid)))
        assert verb(core, capfdbinary, "exit", e.path, "--now", "normal", *CONFIG)[0] == 4
        assert seen.read_bytes() == b"seen=Ubuntu:4242:99:sleep\n"


def test_each_verb_sweeps_only_its_own_entries(core, wsl, use, make, capfdbinary, monkeypatch):
    monkeypatch.setattr(wsl, "snapshot", lambda: {50: 5})
    orphan, sibling = make(1), make(2, wrapper_pid=50, wrapper_start=5)
    other = make(3, issue="Issue-2", wrapper_pid=50, wrapper_start=5)
    directory = os.path.dirname(orphan.path)

    def asked(fake):
        return sorted(w for a in fake.scans() for w in a if w.startswith("tok-"))
    fake = use(b"Ubuntu\n", ubuntu="survived")
    verb(core, capfdbinary, "exit", sibling.path, "--now", "normal", *CONFIG)
    assert asked(fake) == ["tok-2"]
    fake = use(b"Ubuntu\n", ubuntu="survived")
    verb(core, capfdbinary, "start", directory, SESSION, *CONFIG)
    assert asked(fake) == ["tok-1"]
    fake = use(b"Ubuntu\n", ubuntu="survived")
    verb(core, capfdbinary, "fire", directory, SESSION, "p", "Issue-1", *CONFIG)
    assert asked(fake) == ["tok-1", "tok-2"]
    assert os.path.exists(other.path)


def test_start_answers_nested_only_for_a_live_carried_wrapper(core, wsl, use, make, capfdbinary, monkeypatch):
    monkeypatch.setattr(wsl, "snapshot", lambda: {50: 5, 60: 6})
    use(b"")
    e = make(1, wrapper_pid=50, wrapper_start=5)
    directory = os.path.dirname(e.path)
    assert verb(core, capfdbinary, "start", directory, SESSION, "--self", 60, "--carried", "tok-1",
                *CONFIG) == (0, [["nested tok-1"]])
    assert verb(core, capfdbinary, "start", directory, SESSION, "--self", 60, "--carried", "tok-9",
                *CONFIG) == (0, [["top"], ["self 6"], ["wsl present"]])
    assert verb(core, capfdbinary, "start", directory, SESSION, "--self", 61,
                *CONFIG) == (0, [["top"], ["wsl present"]])


def test_start_ends_orphans_and_counts_them(core, wsl, use, make, capfdbinary):
    use(b"Ubuntu\n", ubuntu="killed")
    e = make(1)
    make(2, wsl="absent")
    code, rows = verb(core, capfdbinary, "start", os.path.dirname(e.path), SESSION, *CONFIG)
    assert (code, rows) == (0, [["top"], ["orphans 1 1 0 0"]])
    assert files(e) == []


def test_fire_says_what_it_found(core, wsl, use, make, capfdbinary, monkeypatch):
    monkeypatch.setattr(wsl, "snapshot", lambda: {50: 5, 77: 8})
    use(b"Ubuntu\n", ubuntu=lambda t, r: (1, b"") if r else (0, answer(t, "survived")))
    e = make(1, process=(77, 8), wrapper_pid=50, wrapper_start=5, cmd="wsl.exe -e x")
    code, rows = verb(core, capfdbinary, "fire", os.path.dirname(e.path), SESSION, "p", "Issue-1", *CONFIG)
    assert code == 0
    assert rows == [
        ["wsl", "survived", e.run, "live", "50", "5", "live", "77", "8", "Ubuntu:4242",
         "noroot=Ubuntu", "wsl.exe -e x"],
        ["wslproc", e.run, "Ubuntu:4242", "99", "survived", "sleep"],
        ["wslnote", e.run, "scan ran without root in Ubuntu"]]


def test_fire_keeps_the_entry_while_its_command_may_live(core, wsl, use, make, capfdbinary, monkeypatch):
    use(b"")
    e = make(process=(77, 5))
    directory = os.path.dirname(e.path)
    monkeypatch.setattr(wsl, "snapshot", lambda: {77: 5})
    _, rows = verb(core, capfdbinary, "fire", directory, SESSION, "p", "Issue-1", *CONFIG)
    assert rows[0][1:9] == ["gone", e.run, "gone", str(GONE[0]), "1", "live", "77", "5"]
    assert os.path.exists(e.path)
    monkeypatch.setattr(wsl, "snapshot", dict)
    _, rows = verb(core, capfdbinary, "fire", directory, SESSION, "p", "Issue-1", *CONFIG)
    assert rows[0][6] == "gone"
    assert files(e) == []


def test_prunable_and_list_call_no_wsl(core, wsl, use, make, capfdbinary, monkeypatch):
    fake = use(b"Ubuntu\n", ubuntu="killed")
    e = make(process=(77, 5))
    directory = os.path.dirname(e.path)
    assert verb(core, capfdbinary, "prunable", directory) == (0, [["0"]])
    monkeypatch.setattr(wsl, "snapshot", lambda: {77: 5})
    assert verb(core, capfdbinary, "prunable", directory) == (0, [])
    _, rows = verb(core, capfdbinary, "list", os.path.dirname(directory))
    assert rows == [["gone-gitbash", SESSION, "p", "Issue-1", e.run, "77", "-"]]
    assert fake.calls == []


def test_a_scanning_verb_without_config_is_a_usage_error(core, wsl, use, make):
    use(b"")
    e = make()
    directory = os.path.dirname(e.path)
    for argv in (["exit", e.path, "--now", "normal"], ["start", directory, SESSION],
                 ["fire", directory, SESSION, "p", "Issue-1"],
                 ["guard", e.path, "--wrapper", "1:1", "--pid-file", "x"]):
        with pytest.raises(core.Usage):
            core.main(argv)


# ---------------------------------------------------------------- the guard


def guard(core, e, pid_file, *extra):
    return core.main(["guard", e.path, "--wrapper", "%d:%d" % GONE, "--pid-file", str(pid_file),
                      *CONFIG, *extra])


def test_the_guard_sweeps_a_dead_wrappers_entry_and_leaves_no_file(core, wsl, use, make, tmp_path):
    fake = use(b"Ubuntu\n", ubuntu="killed")
    e = make()
    assert guard(core, e, tmp_path / "none") == 0
    assert fake.asked() == ["Ubuntu"] and files(e) == []


def test_the_guard_reads_the_process_list_once_and_then_waits(wsl, monkeypatch):
    looks = []
    monkeypatch.setattr(wsl, "snapshot", lambda: looks.append(1) or {50: 5})

    class Kernel:
        answers = [258, 258, 0]                # WAIT_TIMEOUT, then signalled

        def WaitForSingleObject(self, _handle, _ms):
            return self.answers.pop(0)
    watch = wsl.Watch(50, 5)
    watch.kernel, watch.handle = Kernel(), 1
    assert [watch.ended(1) for _ in range(3)] == [False, False, True]
    assert len(looks) == 1


def test_the_guard_looks_again_after_a_list_that_failed(wsl, monkeypatch):
    lists = [None, {50: 6}]
    monkeypatch.setattr(wsl, "snapshot", lambda: lists.pop(0))
    watch = wsl.Watch(50, 5)
    watch.handle = None
    assert [watch.ended(0.01), watch.ended(0.01)] == [False, True]


def test_an_idle_guard_records_and_does_not_sweep(core, wsl, use, make, tmp_path, monkeypatch):
    fake = use(b"Ubuntu\n", ubuntu="killed")
    monkeypatch.setattr(wsl, "snapshot", lambda: {77: 5})
    monkeypatch.setattr(wsl, "unix_us", lambda _creation: 100)
    e = make()
    (tmp_path / "pid").write_bytes(b"77 101\n")
    assert guard(core, e, tmp_path / "pid", "--test-guard-idle") == 0
    assert fake.calls == [] and files(e) == ["proc." + e.run, "run." + e.run]
    assert core.parse_entry(e.path).process == (77, 5)


def test_a_process_that_began_after_the_pid_was_read_is_not_recorded(core, wsl, use, make, tmp_path, monkeypatch):
    use(b"")
    monkeypatch.setattr(wsl, "snapshot", lambda: {77: 5})
    monkeypatch.setattr(wsl, "unix_us", lambda _creation: 102)
    e = make()
    (tmp_path / "pid").write_bytes(b"77 101\n")
    guard(core, e, tmp_path / "pid", "--test-guard-idle")
    assert files(e) == ["run." + e.run]


def test_a_sibling_written_after_removal_removes_itself(wsl, make):
    e = make()
    os.unlink(e.path)
    wsl.write_sibling(e, "proc.", b"77 5\n")
    assert files(e) == []


@pytest.mark.skipif(os.name != "nt", reason="the Windows clock")
def test_a_creation_time_is_on_the_clock_of_the_stamp(core):
    m = core.wsl_side()
    mine = m.unix_us(m.snapshot()[os.getpid()])
    assert 0 < time.time() * 1e6 - mine < 3600 * 1e6


# ---------------------------------------------------------------- the host


def test_each_host_refuses_the_others_entries(core, make):
    e = make()
    with pytest.raises(core.Invalid, match="missing-wsl"):
        make(2, wsl=None)
    with pytest.raises(core.Invalid, match="bad-wsl_distro"):
        make(3, wsl_distro="-x")
    with pytest.raises(core.Invalid, match="foreign-host"):
        make(4, host=None, boot="0" * 36, wsl=None)
    core.HOST = "linux"
    with pytest.raises(core.Invalid, match="foreign-host"):
        core.parse_entry(e.path)


def test_a_32_bit_python_looks_in_sysnative(core, monkeypatch):
    m = core.wsl_side()
    monkeypatch.setenv("SystemRoot", "R")
    monkeypatch.setattr(m.sys, "maxsize", 2 ** 31 - 1)
    assert m.system_dir() == os.path.join("R", "Sysnative")
    monkeypatch.setattr(m.sys, "maxsize", 2 ** 63 - 1)
    assert m.system_dir() == os.path.join("R", "System32")
