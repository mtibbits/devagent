"""Tests for scripts/lib/launch_start.py (#1154): the rules and text of
/devagent:launch <project> <issue> <host>.

The functions are called directly with literal values; the CLI legs write the
files launch-target.sh and launch.sh write and run the script as they do. Every
expected line is a literal.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
START = REPO / "scripts" / "lib" / "launch_start.py"


def _module():
    spec = importlib.util.spec_from_file_location("launch_start_under_test", START)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


LS = _module()

PROMPT_NEXT = (
    "This background session works on devagent Issue-42 for devagent. First run printenv "
    "DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE; if it does not print devagent and "
    "Issue-42, stop and report that the pin is missing, without running any devagent "
    "command. Otherwise run /devagent:next devagent --auto now, then keep chaining with "
    "/devagent:next devagent --auto until devagent itself stops: at a phase break, at a "
    "STUCK step, or at a question for the operator. Follow devagent's gates. Do not edit "
    "devagent's config. Worktree preference: work in place in Issue-42's recorded tree, "
    "which is the worktree_path devagent records for it, else the project's source_dir; "
    "do not create or enter any other worktree (no EnterWorktree, no git worktree add). "
    "Do not merge, push or open a pull request outside devagent's own steps.")


def bg(state="working", cwd="/s/devagent", id_="abc12345", name="devagent-7", **kw):
    r = {"kind": "background", "id": id_, "state": state, "name": name, "cwd": cwd}
    r.update(kw)
    return r


def ia(status="busy", cwd="/s/devagent", name="term", **kw):
    r = {"kind": "interactive", "status": status, "name": name, "cwd": cwd}
    r.update(kw)
    return r


# ---- tree containment -------------------------------------------------------

def test_in_tree_whole_parts():
    roots = ["/s/devagent"]
    assert LS.in_tree("/s/devagent", roots)
    assert LS.in_tree("/s/devagent/x", roots)
    assert not LS.in_tree("/s/devagent2", roots)
    assert not LS.in_tree("/s/dev", roots)
    assert not LS.in_tree("/s/devagent", ["/s/dev"])
    assert not LS.in_tree("/s/devagent", ["/s/devagent2"])


def test_in_tree_worktree_root_and_claude_worktree():
    roots = ["/s/devagent", "/s/devagent-wt"]
    assert LS.in_tree("/s/devagent-wt/issue-3", roots)
    assert LS.in_tree("/s/devagent/.claude/worktrees/issue-5", roots)
    assert not LS.in_tree("/s/devagent-wtx/issue-3", roots)


def test_in_tree_realpath_both_sides(tmp_path):
    real = tmp_path / "real"
    (real / "sub").mkdir(parents=True)
    link = tmp_path / "link"
    link.symlink_to(real)
    assert LS.in_tree(str(link / "sub"), [str(real)])
    assert LS.in_tree(str(real / "sub"), [str(link)])


# ---- the busy rule (F1) -----------------------------------------------------

def test_blocking_states():
    roots = ["/s/devagent"]
    counted = [
        bg("done", pid=4242),
        bg("blocked"),
        bg("failed"),
        bg("working"),
        bg("mystery"),
        {"kind": "background", "id": "x1", "cwd": "/s/devagent"},
        ia(),
        ia(status="idle"),
    ]
    not_counted = [
        bg("done"),
        bg("stopped"),
        bg("done", pid=None),
        {"kind": "background", "id": "x2", "state": "working"},   # no cwd
        bg("working", cwd="/s/devagent2"),
    ]
    assert LS.blocking(counted + not_counted, roots) == counted


def test_busy_line_background():
    assert LS.busy_line(bg("blocked"), "ssh nuc, then ") == (
        "background abc12345 (blocked): to continue it, ssh nuc, then claude attach abc12345; "
        "to end it, ssh nuc, then claude stop abc12345")
    assert LS.busy_line(bg("done", pid=1), "") == (
        "background abc12345 (done): to continue it, claude attach abc12345; "
        "to end it, claude stop abc12345")


def test_busy_line_failed():
    assert LS.busy_line(bg("failed"), "ssh nuc, then ") == (
        "background abc12345 (failed): remove it with ssh nuc, then claude rm abc12345")


def test_busy_line_interactive_no_name():
    assert LS.busy_line(ia(), "") == 'interactive "term" (busy): close it, or launch for another machine'
    rec = {"kind": "interactive", "status": "idle", "cwd": "/s/devagent",
           "sessionId": "0123456789abcdef"}
    assert LS.busy_line(rec, "") == "interactive 01234567 (idle): close it, or launch for another machine"
    assert LS.busy_line({"kind": "interactive", "cwd": "/s"}, "") == "interactive (?): close it, or launch for another machine"


def test_busy_line_bad_id():
    assert LS.busy_line(bg("blocked", id_="-rf"), "") == (
        "background -rf (blocked): (id not shown: unexpected characters)")


# ---- the state file and the first command ------------------------------------

def test_state_missing_vs_unreadable(tmp_path):
    assert LS.state_facts(str(tmp_path / "nope.toml"), "Issue-1") == []
    bad = tmp_path / "bad.toml"
    bad.write_text("this is = = not toml\n")
    with pytest.raises(LS.Unreadable):
        LS.state_facts(str(bad), "Issue-1")
    with pytest.raises(LS.Unreadable):
        LS.state_facts(str(tmp_path), "Issue-1")


def test_state_facts_reads_active_parked_context(tmp_path):
    f = tmp_path / "s.toml"
    f.write_text('active_issue = "Issue-1"\n[parked]\n"Issue-2" = true\n'
                 '[context."Issue-3"]\nbranch = "b"\n')
    assert LS.state_facts(str(f), "Issue-1") == ['active']
    assert LS.state_facts(str(f), "Issue-2") == ['parked']
    assert LS.state_facts(str(f), "Issue-3") == ['context']
    assert LS.state_facts(str(f), "Issue-4") == []


def test_state_facts_reads_pulled(tmp_path):
    f = tmp_path / "s.toml"
    f.write_text('[pulled]\n"Issue-42" = true\n')
    assert LS.state_facts(str(f), "Issue-42") == ['pulled']
    assert LS.state_facts(str(f), "Issue-4") == []
    assert LS.state_facts(str(tmp_path / "nope.toml"), "Issue-42") == []


@pytest.mark.parametrize("places,glyph,want", [
    (['active'], "x", "finished"),
    ([], "x", "finished"),         # no state file
    (['parked'], "x", "finished"),          # leftover [parked] + cleanup done
    ([], None, "/devagent:pull devagent 42 --origin"),
    (['active'], None, "/devagent:pull devagent 42 --origin"),   # no checklist
    ([], " ", "/devagent:pull devagent 42 --origin"),   # not named
    (['parked'], " ", "/devagent:resume devagent Issue-42"),
    (['context'], " ", "/devagent:next devagent --auto"),
    (['active'], "-", "/devagent:next devagent --auto"),
    (['active'], "~", "/devagent:next devagent --auto"),
    (['pulled'], " ", "/devagent:next devagent --auto"),   # #1155: pulled only
    (['pulled'], None, "/devagent:pull devagent 42 --origin"),
    (['pulled'], "x", "finished"),
])
def test_first_command_rows(places, glyph, want):
    assert LS.first_command("devagent", "42", "Issue-42", places, glyph) == want


def test_first_command_agrees_with_has_issue():
    """#1155: pull or finished exactly when has_issue is false."""
    import itertools
    for facts in itertools.product((False, True), repeat=4):
        for glyph in (None, "x", " ", "-", "~"):
            places = [p for p, f in zip(LS.PLACES, facts) if f]
            first = LS.first_command("devagent", "42", "Issue-42", places, glyph)
            has = LS.has_issue(places, LS.checklist_state(glyph))
            assert (first in ("finished", "/devagent:pull devagent 42 --origin")) == (not has), (
                facts, glyph, first)


# ---- #1155: the ask answer -----------------------------------------------------

ASK_KEYS = {"v", "mode", "result", "code", "reason", "project", "issue", "places", "checklist",
            "os"}
SEEDS = {
    "active": 'active_issue = "Issue-42"\n',
    "parked": '[parked]\n"Issue-42" = true\n',
    "context": '[context."Issue-42"]\nbranch = "b"\n',
    "pulled": '[pulled]\n"Issue-42" = true\n',
}


@pytest.mark.parametrize("places", [["active"], ["parked"], ["context"], ["pulled"],
                                    ["active", "parked", "context", "pulled"]])
@pytest.mark.parametrize("glyph,checklist,has", [
    (" ", "open", True), ("x", "finished", False), (None, "none", False), ("-", "open", True)])
def test_ask_answer_places_and_checklist(tmp_path, places, glyph, checklist, has):
    f = tmp_path / "s.toml"
    top = SEEDS["active"] if "active" in places else ""
    f.write_text(top + "".join(SEEDS[p] for p in places if p != "active"))
    a = LS.ask_answer("devagent", "Issue-42", str(f), glyph, "Linux")
    assert set(a) == ASK_KEYS
    assert a == {"v": 1, "mode": "ask", "result": "asked", "code": 0, "reason": "asked",
                 "project": "devagent", "issue": "Issue-42", "places": places,
                 "checklist": checklist, "os": "Linux"}
    assert LS.has_issue(a["places"], a["checklist"]) is has


def test_ask_answer_missing_state_has_no_places(tmp_path):
    a = LS.ask_answer("devagent", "Issue-42", str(tmp_path / "nope.toml"), " ", "Linux")
    assert (a["places"], a["checklist"]) == ([], "open")
    assert LS.has_issue(a["places"], a["checklist"]) is False


def test_ask_answer_unreadable_is_not_missing(tmp_path):
    bad = tmp_path / "bad.toml"
    bad.write_text("this is = = not toml\n")
    for path in (bad, tmp_path):
        a = LS.ask_answer("devagent", "Issue-42", str(path), " ", "Linux")
        assert (a["reason"], a["mode"], a["code"]) == ("state-unreadable", "ask", 6)
        assert a["path"] == str(path) and a["detail"]


def test_cli_ask(tmp_path):
    f = tmp_path / "s.toml"
    f.write_text(SEEDS["pulled"])
    p = subprocess.run([sys.executable, str(START), "ask", "devagent", "Issue-42", str(f), "none",
                        "Darwin"], capture_output=True)
    assert p.returncode == 0
    assert json.loads(p.stdout) == {
        "v": 1, "mode": "ask", "result": "asked", "code": 0, "reason": "asked",
        "project": "devagent", "issue": "Issue-42", "places": ["pulled"], "checklist": "none",
        "os": "Darwin"}


def test_ask_answer_carries_os(tmp_path):
    # #1156: the asked line carries the target's cleaned `uname -s` as `os`.
    f = tmp_path / "s.toml"
    f.write_text(SEEDS["pulled"])
    a = LS.ask_answer("devagent", "Issue-42", str(f), " ", "Linux")
    assert a["os"] == "Linux"
    assert {k: v for k, v in a.items() if k != "os"} == {
        "v": 1, "mode": "ask", "result": "asked", "code": 0, "reason": "asked",
        "project": "devagent", "issue": "Issue-42", "places": ["pulled"], "checklist": "open"}


def test_ask_answer_refusal_has_no_os(tmp_path):
    a = LS.ask_answer("devagent", "Issue-42", str(tmp_path), " ", "Linux")
    assert a["reason"] == "state-unreadable" and "os" not in a


def test_ask_reading_ignores_os_key():
    # #1156 U2: a launcher built before #1156 reads an answer carrying `os` the same.
    base = {"v": 1, "mode": "ask", "result": "asked", "code": 0, "reason": "asked",
            "project": "devagent", "issue": "Issue-42", "checklist": "open"}
    for places in (["pulled"], []):
        plain = dict(base, places=places)
        with_os = dict(plain, os="Linux")
        def out(a):
            return (b"devagent-launch v1 9.9.9 /fake\n" + json.dumps(a).encode() + b"\n")
        reading = LS.ask_reading("ssh", 0, out(plain), b"", 20)
        assert reading[0] == ("has" if places else "not")
        assert LS.ask_reading("ssh", 0, out(with_os), b"", 20) == reading


# ---- the prompt and the argv --------------------------------------------------

def test_prompt_exact():
    assert LS.prompt("devagent", "Issue-42", "/devagent:next devagent --auto") == PROMPT_NEXT
    for first in ("/devagent:pull devagent 42 --origin", "/devagent:resume devagent Issue-42"):
        p = LS.prompt("devagent", "Issue-42", first)
        assert p == PROMPT_NEXT.replace("run /devagent:next devagent --auto now",
                                        "run %s now" % first)
        assert not p.startswith("/")
        assert p.startswith("This background session works on devagent Issue-42 for devagent. "
                            "First run printenv DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE;")


def test_claude_argv_exact():
    argv = LS.claude_argv("devagent", "42", "Issue-42", "PROMPT")
    assert argv == ["claude", "--bg", "-n", "devagent-42", "--settings",
                    '{"env":{"DEVAGENT_ACTIVE_PROJECT":"devagent",'
                    '"DEVAGENT_ACTIVE_ISSUE":"Issue-42"},'
                    '"worktree":{"bgIsolation":"none"}}', "--", "PROMPT"]
    assert argv[-2] == "--"
    banned = {"--dangerously-skip-permissions", "--allow-dangerously-skip-permissions",
              "--permission-mode", "--allowedTools", "--allowed-tools", "--disallowedTools",
              "--disallowed-tools", "--tools"}
    assert not banned & set(argv)
    assert json.loads(argv[5]) == {"env": {"DEVAGENT_ACTIVE_PROJECT": "devagent",
                                           "DEVAGENT_ACTIVE_ISSUE": "Issue-42"},
                                   "worktree": {"bgIsolation": "none"}}


# ---- confirmation ------------------------------------------------------------

def test_confirm():
    old = bg("stopped", id_="old11111", name="devagent-42")
    new = bg("working", id_="new22222", name="devagent-42")
    other = bg("working", id_="oth33333", name="other-1")
    assert LS.confirm({"old11111"}, [old, other], "devagent-42") is None
    assert LS.confirm({"old11111"}, [old, new, other], "devagent-42") is new
    failed = bg("failed", id_="new22222", name="devagent-42")
    assert LS.confirm({"old11111"}, [old, failed], "devagent-42") is failed


PLAN = {"project": "devagent", "issue": "Issue-42", "name": "devagent-42",
        "first": "/devagent:next devagent --auto", "folder": "/s/devagent"}
NEW = bg("working", id_="new22222", name="devagent-42")


def _cr(records, rc=0, out="backgrounded · new22222 · devagent-42\n", err="", last=True):
    return LS.confirm_result(PLAN, {"old11111"}, records, rc, out, err, last)


def test_confirm_policy():
    trust = "Workspace not trusted. Run claude in /s/devagent once\n"
    # untrusted wins, at any rc and even if a record is listed
    for rc in (0, 1, 7):
        r = _cr([NEW], rc=rc, err=trust, last=False)
        assert (r["reason"], r["code"], r["folder"]) == ("untrusted", 8, "/s/devagent")
        assert _cr([], rc=rc, err="x\n" + trust)["reason"] == "untrusted"
    # a listed new record beats a non-zero rc
    r = _cr([NEW], rc=1, last=False)
    assert (r["result"], r["reason"], r["code"], r["id"]) == ("started", "started", 0, "new22222")
    assert "1" in r["detail"]
    r = _cr([NEW], rc=0, last=False)
    assert (r["reason"], r["name"], r["first"]) == ("started", "devagent-42", PLAN["first"])
    # listed failed
    r = _cr([bg("failed", id_="new22222", name="devagent-42")], last=False)
    assert (r["reason"], r["code"]) == ("listed-failed", 8)
    # not listed yet: keep polling, unless last
    assert _cr([], last=False) is None
    assert _cr(None, last=False) is None          # a failed agents call is retried
    r = _cr([], rc=0, last=True)
    assert (r["reason"], r["code"]) == ("not-listed", 8)
    r = _cr(None, rc=0, last=True)
    assert r["reason"] == "not-listed"
    # a non-zero rc and nothing listed: bg-error (no need to wait out the deadline)
    r = _cr([], rc=3, out="boom\n", last=False)
    assert (r["reason"], r["code"], r["output"]) == ("bg-error", 8, "boom\n")


# ---- results (the D8 contract) ----------------------------------------------

def test_result_codes_and_required_keys():
    assert LS.CODES == {
        "started": 0, "busy": 7, "finished": 7, "config": 6, "bad-issue-id": 6,
        "not-configured": 6, "no-origin": 6, "state-unreadable": 6, "agents-unreadable": 6,
        "windows": 6, "untrusted": 8, "bg-error": 8, "not-listed": 8, "listed-failed": 8}
    r = LS.result("busy", project="p", issue="Issue-1", sessions=[])
    assert r == {"v": 1, "result": "refused", "code": 7, "reason": "busy", "project": "p",
                 "issue": "Issue-1", "sessions": []}
    assert LS.result("started", name="n", id="i", first="f", folder="d",
                     output="o")["result"] == "started"
    assert LS.result("bg-error", name="n", output="o", detail="d", rc=3)["result"] == "failed"
    with pytest.raises(KeyError):
        LS.result("busy")                      # sessions missing
    with pytest.raises(KeyError):
        LS.result("no-such-reason")


# ---- render (the launcher's lines and exit) ----------------------------------

HDR = "devagent-launch v1 3.6.0 /home/u/.claude/plugins/cache/devagent/devagent/3.6.0\n"


def R(reason, **kw):
    kw.setdefault("project", "devagent")
    kw.setdefault("issue", "Issue-42")
    return json.dumps(LS.result(reason, **kw)) + "\n"


def rend(out, rc=0, err="", mode="ssh", dest="me@nuc", secs=90, host="nuc"):
    return LS.render(host, mode, dest, rc, out.encode("utf-8"), err.encode("utf-8"), secs)


STARTED = dict(name="devagent-42", id="new22222", first="/devagent:next devagent --auto",
               folder="/s/devagent", output="backgrounded · new22222\n")


def test_render_started_ssh_and_local():
    out, err, code = rend(HDR + R("started", **STARTED))
    assert (code, err) == (0, "")
    assert out == ("launch: started devagent-42 on nuc\n"
                   "  id:     new22222\n"
                   "  first:  /devagent:next devagent --auto\n"
                   "  reach:  ssh me@nuc, then on that machine: claude attach new22222\n")
    out, err, code = rend(HDR + R("started", **STARTED), mode="local", dest="-")
    assert out.splitlines()[3] == "  reach:  claude attach new22222"


def E(out, **kw):
    o, err, code = rend(out, **kw)
    assert o == ""
    return err, code


@pytest.mark.parametrize("payload,want,code", [
    (R("finished", detail="cleanup [x]"),
     "launch: the checklist on nuc shows Issue-42 finished", 7),
    (R("config", detail="config is not valid TOML"),
     "launch: the config of devagent 3.6.0 on nuc is unusable (config is not valid TOML); "
     "fix it there", 6),
    (R("bad-issue-id", detail="it must match [A-Za-z0-9_-]+", issue="Is sue-42"),
     "launch: on nuc, 'Is sue-42' is not a usable issue id (it must match [A-Za-z0-9_-]+)", 6),
    (R("not-configured", detail="-"), "launch: project 'devagent' is not configured on nuc", 6),
    (R("no-origin", detail="-"),
     "launch: project 'devagent' has no origin issue source on nuc", 6),
    (R("state-unreadable", detail="-", path="/h/state/devagent.toml"),
     "launch: devagent 3.6.0 on nuc cannot read its state file /h/state/devagent.toml", 6),
    (R("agents-unreadable", detail="claude exit 1: boom"),
     "launch: devagent 3.6.0 cannot list the sessions on nuc (claude exit 1: boom), so "
     "nothing was started", 6),
    (R("windows", detail="MINGW64_NT"),
     "launch: nuc runs Windows, where launch does not start background sessions yet; "
     "start one there by hand", 6),
    (R("untrusted", name="devagent-42", output="x", detail="-", folder="/s/devagent"),
     "launch: Claude Code on nuc does not trust /s/devagent; on nuc, run claude in that "
     "folder once and accept the trust prompt, then launch again", 8),
    (R("bg-error", name="devagent-42", output="boom\nbang\n", detail="-", rc=3),
     "launch: claude --bg on nuc exited 3; it printed: boom / bang", 8),
    (R("not-listed", name="devagent-42", output="hm\n", detail="-"),
     "launch: the new session devagent-42 did not appear in nuc's session list; "
     "claude --bg printed: hm", 8),
    (R("listed-failed", name="devagent-42", output="hm\n", detail="-"),
     "launch: the new session devagent-42 on nuc failed; claude --bg printed: hm", 8),
])
def test_render_each_reason(payload, want, code):
    err, got = E(HDR + payload)
    assert (err, got) == (want + "\n", code)


def test_render_busy():
    sessions = [bg("blocked"), bg("failed", id_="ff000000"), ia(name=None, sessionId="0123456789")]
    err, code = E(HDR + R("busy", sessions=sessions))
    assert code == 7
    assert err == (
        "launch: nuc already has a session in devagent's tree, so nothing was started: "
        "background abc12345 (blocked): to continue it, ssh me@nuc, then claude attach abc12345; "
        "to end it, ssh me@nuc, then claude stop abc12345 | background ff000000 (failed): "
        "remove it with ssh me@nuc, then claude rm ff000000 | interactive 01234567 (busy): close it, or launch for another machine\n")


def test_render_launcher_side_reasons():
    assert E("devagent-launch v1 -\n", rc=0) == (
        "launch: devagent is not installed on nuc (no devagent entry in its "
        "installed_plugins.json)\n", 6)
    assert E("", rc=127, err="sh: 1: python3: not found\n") == (
        "launch: nuc could not run launch's locator (exit 127: sh: 1: python3: not found); "
        "it needs python3 and devagent there\n", 6)
    assert E("devagent-launch v1 3.4.0 /p/devagent/3.4.0\n", rc=127,
             err="bash: /p/devagent/3.4.0/scripts/launch-target.sh: No such file\n") == (
        "launch: devagent 3.4.0 at /p/devagent/3.4.0 on nuc has no launch-target.sh; "
        "update devagent there\n", 6)
    assert E(HDR + '{"v":2,"result":"started"}\n') == (
        "launch: nuc runs a newer devagent (3.6.0, answer v2); update devagent on this "
        "machine\n", 6)
    assert E(HDR, rc=1, err="Traceback\nKeyError: x\n") == (
        "launch: launch-target failed on nuc (devagent 3.6.0, exit 1): KeyError: x\n", 6)
    assert E(HDR + "not json\n", rc=0) == (
        "launch: launch-target failed on nuc (devagent 3.6.0, exit 0): (no message)\n", 6)
    assert E(HDR + '{"v":1,"result":"refused","reason":"weird"}\n')[1] == 6
    assert E("", rc=255, err="debug\nssh: connect to host nuc port 22: refused\n") == (
        "launch: ssh to nuc failed (exit 255): ssh: connect to host nuc port 22: refused\n", 6)
    for rc in (124, 137):
        assert E(HDR, rc=rc) == (
            "launch: nuc gave no answer within 90 s; a session may have started there, "
            "so check /devagent:launch --list\n", 6)


def test_render_last_json_line_wins():
    stray = '{"v":1,"result":"refused","reason":"finished","issue":"Issue-1","code":7}\n'
    out, err, code = rend(HDR + stray + "noise\n" + R("started", **STARTED))
    assert code == 0 and out.startswith("launch: started devagent-42 on nuc\n")


def test_render_cuts_output_at_400():
    err, _ = E(HDR + R("bg-error", name="n", output="y" * 1000, detail="-", rc=3))
    assert err == "launch: claude --bg on nuc exited 3; it printed: " + "y" * 400 + "\n"


def test_render_sanitizes_target_text():
    bad = "a\x1bb\rc\x07d\u202ee\ud800f"
    shown = "a?b?c?d?e?f"
    sessions = [bg("blocked", id_="abc12345", name=bad)]
    err, _ = E(HDR + R("bg-error", name=bad, output=bad, detail="-", rc=3))
    assert err == "launch: claude --bg on nuc exited 3; it printed: %s\n" % shown
    out, _, _ = rend(HDR + R("started", name=bad, id=bad, first="f", folder="d", output=""))
    assert out.splitlines()[0] == "launch: started %s on nuc" % shown
    assert out.splitlines()[1] == "  id:     %s" % shown
    assert out.splitlines()[3] == "  reach:  (id not shown: unexpected characters)"
    err, _ = E("devagent-launch v1 3.\x1b6 /p\n" + R("state-unreadable", detail="-", path=bad))
    assert err == "launch: devagent 3.?6 on nuc cannot read its state file %s\n" % shown
    assert "\x1b" not in E(HDR + R("busy", sessions=sessions))[0]


# ---- the CLI ------------------------------------------------------------------

def _run(argv, **kw):
    return subprocess.run([sys.executable, str(START)] + argv, capture_output=True, **kw)


def test_cli_render(tmp_path):
    (tmp_path / "out").write_bytes((HDR + R("started", **STARTED)).encode())
    (tmp_path / "err").write_bytes(b"")
    p = _run(["render", "nuc", "ssh", "me@nuc", "0", str(tmp_path / "out"),
              str(tmp_path / "err"), "90"])
    assert p.returncode == 0
    assert p.stdout.decode().startswith("launch: started devagent-42 on nuc\n")
    (tmp_path / "out").write_bytes((HDR + R("finished", detail="-")).encode())
    p = _run(["render", "nuc", "ssh", "me@nuc", "0", str(tmp_path / "out"),
              str(tmp_path / "err"), "90"])
    assert (p.returncode, p.stdout) == (7, b"")
    assert p.stderr.decode() == "launch: the checklist on nuc shows Issue-42 finished\n"


def test_cli_render_bad_argv_exits_1(tmp_path):
    for argv in (["render"], ["render", "nuc", "ssh", "-", "x", "a", "b", "90"],
                 ["render", "nuc", "telnet", "-", "0", "a", "b", "90"]):
        assert _run(argv).returncode == 1
    assert _run(["nope"]).returncode == 2


def test_cli_result():
    p = _run(["result", "no-origin", "project=devagent", "issue=Issue-4", "detail=x"])
    assert p.returncode == 0
    assert json.loads(p.stdout) == {"v": 1, "result": "refused", "code": 6,
                                    "reason": "no-origin", "project": "devagent",
                                    "issue": "Issue-4", "detail": "x"}


def test_cli_sanitize():
    p = _run(["sanitize", "a\x1bb‮c"])
    assert (p.returncode, p.stdout.decode()) == (0, "a?b?c\n")


# ---- final review fixes ------------------------------------------------------

def test_state_unreadable_dir_is_not_missing(tmp_path, monkeypatch):
    real = LS.os.lstat

    def denied(p, *a, **kw):
        if str(p).endswith("s.toml"):
            raise PermissionError(13, "Permission denied", str(p))
        return real(p, *a, **kw)
    monkeypatch.setattr(LS.os, "lstat", denied)
    with pytest.raises(LS.Unreadable):
        LS.state_facts(str(tmp_path / "s.toml"), "Issue-1")
    assert LS.state_facts(str(tmp_path / "nope" / "x.toml"), "Issue-1") == []


def test_confirm_failed_poll_is_retried_not_read_as_unlisted():
    assert _cr(None, rc=1, last=False) is None              # list unknown: poll again
    r = _cr([NEW], rc=1, last=False)                        # listed next poll: it started
    assert r["reason"] == "started"
    r = _cr(None, rc=1, last=True)
    assert (r["reason"], r["code"]) == ("bg-error", 8)


def test_confirm_untrusted_line_on_stdout():
    r = _cr([], rc=1, out="Workspace not trusted. Run claude in /s once\n", err="", last=False)
    assert r["reason"] == "untrusted"


def test_confirm_timed_out_start_waits_for_the_deadline():
    for rc in (124, 137):
        assert _cr([], rc=rc, last=False) is None          # keep polling
        r = _cr([NEW], rc=rc, last=False)
        assert r["reason"] == "started"                    # it did start
        r = _cr([], rc=rc, last=True)
        assert (r["reason"], r["rc"]) == ("bg-error", rc)


def test_render_timed_out_start_may_have_started():
    for rc in (124, 137):
        err, code = E(HDR + R("bg-error", name="devagent-42", output="", detail="-", rc=rc))
        assert (err, code) == (
            "launch: claude --bg on nuc gave no answer within its start time; a session may "
            "have started there, so check /devagent:launch --list\n", 8)


def test_render_ssh_drop_after_header_may_have_started():
    assert E(HDR, rc=255, err="Connection to nuc closed by remote host.\n") == (
        "launch: ssh to nuc dropped after devagent 3.6.0 answered (exit 255): Connection to "
        "nuc closed by remote host.; a session may have started there, so check "
        "/devagent:launch --list\n", 6)
    # without a header, 255 is still a plain ssh failure
    assert E("", rc=255, err="ssh: no route\n")[0] == (
        "launch: ssh to nuc failed (exit 255): ssh: no route\n")


def test_header_reads_and_cleans_the_version(tmp_path):
    (tmp_path / ".claude-plugin").mkdir()
    (tmp_path / ".claude-plugin" / "plugin.json").write_text('{"version": "3.6.0 x"}')
    assert LS.header(str(tmp_path)) == "devagent-launch v1 3.6.0?x " + str(tmp_path)
    assert LS.header(str(tmp_path / "none")) == "devagent-launch v1 ? " + str(tmp_path / "none")


# ---- #1155: the launcher reads the ask answers and decides ----------------------

AHDR = b"devagent-launch v1 4.2.0 /p\n"


def _ask_line(**over):
    a = {"v": 1, "mode": "ask", "result": "asked", "code": 0, "reason": "asked",
         "project": "devagent", "issue": "Issue-42", "places": ["pulled"], "checklist": "open"}
    a.update(over)
    return (json.dumps(a) + "\n").encode()


def _refusal(reason, **keys):
    return (json.dumps(LS.result(reason, project="devagent", issue="Issue-42", mode="ask",
                                 **keys)) + "\n").encode()


@pytest.mark.parametrize("mode,rc,out,err,want", [
    ("none", 0, b"", b"", "not reachable from here (its [hosts] entry has no ssh)"),
    ("ssh", 124, AHDR, b"", "no answer within 20 s"),
    ("local", 137, b"", b"", "no answer within 20 s"),
    ("ssh", 255, b"", b"ssh: connect to host nuc port 22: Connection refused\n",
     "ssh exit 255: ssh: connect to host nuc port 22: Connection refused"),
    ("local", 1, b"", b"sh: python3: not found\n",
     "could not run launch's locator (exit 1: sh: python3: not found); it needs python3 and "
     "devagent there"),
    ("ssh", 0, b"devagent-launch v1 -\n", b"", "devagent is not installed there"),
    ("ssh", 127, AHDR, b"bash: launch-target.sh: No such file\n",
     "devagent 4.2.0 at /p has no launch-target.sh; update devagent there"),
    ("ssh", 255, AHDR, b"Connection reset\n",
     "ssh dropped after devagent 4.2.0 answered (exit 255): Connection reset"),
    ("ssh", 1, AHDR, b"Traceback\nKeyError: boom\n",
     "launch-target failed (devagent 4.2.0, exit 1): KeyError: boom"),
    ("ssh", 0, AHDR + b"not json\n", b"",
     "launch-target failed (devagent 4.2.0, exit 0): (no message)"),
    ("ssh", 0, AHDR + b'{"v":2,"result":"asked"}\n', b"",
     "it runs a newer devagent (4.2.0, answer v2); update devagent on this machine"),
    ("ssh", 0, AHDR + (json.dumps(LS.result("finished", project="devagent", issue="Issue-42",
                                           detail="cleanup [x]")) + "\n").encode(), b"",
     "devagent 4.2.0 at /p there is too old to answer; update devagent there"),
    ("ssh", 0, AHDR + _refusal("not-configured", detail="-"), b"",
     "project 'devagent' is not configured there"),
    ("ssh", 0, AHDR + _refusal("no-origin", detail="issue_source.repo is not set"), b"",
     "project 'devagent' has no origin issue source there"),
    ("ssh", 0, AHDR + _refusal("config", detail="no config.toml at /x"), b"",
     "its config is unusable (no config.toml at /x)"),
    ("ssh", 0, AHDR + _refusal("state-unreadable", path="/s.toml", detail="bad"), b"",
     "devagent 4.2.0 cannot read its state file /s.toml (bad)"),
    ("ssh", 0, AHDR + (json.dumps(LS.result("bad-issue-id", project="devagent",
                                           issue="Is sue-42", mode="ask",
                                           detail="an issue id must match [A-Za-z0-9_-]+"))
                      + "\n").encode(), b"",
     "'Is sue-42' is not a usable issue id there (an issue id must match [A-Za-z0-9_-]+)"),
    ("ssh", 0, AHDR + _refusal("windows", detail="MINGW64"), b"", "unexpected answer windows"),
    ("ssh", 0, AHDR + _ask_line(places="pulled"), b"", "unexpected answer asked"),
    ("ssh", 0, AHDR + _ask_line(places=["pulled", "elsewhere"]), b"", "unexpected answer asked"),
    ("ssh", 0, AHDR + _ask_line(checklist="done"), b"", "unexpected answer asked"),
])
def test_ask_reading_silent_reasons(mode, rc, out, err, want):
    assert LS.ask_reading(mode, rc, out, err, 20) == ("silent", want)


def test_ask_reading_control_characters_shown_as_question_marks():
    assert LS.ask_reading("ssh", 255, b"", b"bad\x1b[2Jline\n", 20) == (
        "silent", "ssh exit 255: bad?[2Jline")


def test_ask_reading_too_old_1154_reply():
    p = subprocess.run([sys.executable, str(START), "result", "config", "project=--ask", "issue=",
                        "detail=launch-target.sh takes <project> <n> <secs> (got 4 arguments)"],
                       capture_output=True, check=True)
    assert LS.ask_reading("ssh", 0, b"devagent-launch v1 4.1.0 /p\n" + p.stdout, b"", 20) == (
        "silent", "devagent 4.1.0 at /p there is too old to answer; update devagent there")


def test_ask_reading_has_and_not():
    assert LS.ask_reading("ssh", 0, AHDR + _ask_line(), b"", 20) == (
        "has", (["pulled"], "open"))
    assert LS.ask_reading("local", 0, AHDR + _ask_line(places=[]), b"", 20) == (
        "not", ([], "open"))
    assert LS.ask_reading("ssh", 0, AHDR + _ask_line(places=["parked"], checklist="finished"),
                          b"", 20) == ("not", (["parked"], "finished"))


def H(*places):
    return ("has", (list(places) or ["pulled"], "open"))


def N(places=(), checklist="open"):
    return ("not", (list(places), checklist))


def S(reason="ssh exit 255: down"):
    return ("silent", reason)


def _where(readings, named=None, modes=("local", "ssh", "ssh"), names=("lap", "nuc", "desk")):
    machines = [(n, m, r) for n, m, r in zip(names, modes, readings)]
    return LS.where(machines, "devagent", "42", "Issue-42", named)


NO_HOLDER = ("launch: no machine has Issue-42, so nothing was started; name the machine to "
             "start it on: /devagent:launch devagent 42 <host>, with <host> one of lap, nuc, desk")
BOTH = ("launch: %s both have Issue-42, so nothing was started; remove the stale entries by "
        "hand on one of them (see \"A stale record\" in /devagent:launch). Do not run cleanup.")


@pytest.mark.parametrize("readings,code,first,index,silent", [
    ((N(), H("pulled"), N()), 0, "launch: nuc has Issue-42 (pulled); launching there", 1, []),
    ((N(), N(), N()), 7, NO_HOLDER, None, []),
    ((N(), H(), H()), 7, BOTH % "nuc and desk", None, []),
    ((N(), H(), S()), 0, "launch: nuc has Issue-42 (pulled); launching there", 1, ["desk"]),
    ((N(), N(), S()), 6,
     "launch: no machine that answered has Issue-42, and desk gave no answer, so nothing was "
     "started: Issue-42 may be there. Fix that, or name the machine: /devagent:launch devagent "
     "42 <host>", None, ["desk"]),
    ((H(), H(), S()), 7, BOTH % "lap and nuc", None, ["desk"]),
])
def test_where_no_host(readings, code, first, index, silent):
    c, out, err, idx = _where(readings)
    assert (c, idx) == (code, index)
    text = out if code == 0 else err
    assert text.split("\n")[0] == first
    for s in silent:
        assert "%s: no answer (ssh exit 255: down)" % s in err or (
            "launch: warning: %s gave no answer (ssh exit 255: down); Issue-42 may also be there"
            % s in out)
    if code == 0:
        assert err == ""


def test_where_no_host_three_holders_and_two_silent():
    c, _, err, _ = _where((H(), H(), H()))
    assert c == 7
    assert err.split("\n")[0] == (
        "launch: lap, nuc and desk all have Issue-42, so nothing was started; remove the stale "
        "entries by hand on all but one of them (see \"A stale record\" in /devagent:launch). "
        "Do not run cleanup.")
    c, _, err, _ = _where((N(), S(), S()))
    assert c == 6
    assert err.startswith("launch: no machine that answered has Issue-42, and nuc and desk gave "
                          "no answer, so nothing was started")


def test_where_named_host():
    one = ("launch: nuc has Issue-42 (pulled), so nothing was started on desk; launch it there: "
           "/devagent:launch devagent 42 nuc")
    c, out, err, idx = _where((N(), H(), N()), named="desk")
    assert (c, err.split("\n")[0], idx, out) == (7, one, None, "")
    c, _, err, _ = _where((N(), H(), H()), named="desk")
    assert (c, err.split("\n")[0]) == (7, BOTH % "nuc and desk")
    c, _, err, _ = _where((N(), N(), S()), named="desk")
    assert (c, err.split("\n")[0]) == (
        6, "launch: desk gave no answer (ssh exit 255: down), so nothing was started")
    c, _, err, _ = _where((N(), H(), S()), named="desk")
    assert (c, err.split("\n")[0]) == (7, one)
    c, out, err, idx = _where((N(), S(), N()), named="desk")
    assert (c, idx, err) == (0, 2, "")
    assert out == ("launch: warning: nuc gave no answer (ssh exit 255: down); Issue-42 may "
                   "also be there\n")
    c, out, err, idx = _where((N(), N(), H()), named="desk")
    assert (c, idx, out, err) == (0, 2, "", "")
    # H without the issue, two others with it: every holder, H not among them.
    c, _, err, _ = _where((H(), H(), N()), named="desk")
    assert (c, err.split("\n")[0]) == (7, BOTH % "lap and nuc")


def test_where_lines_list_every_entry():
    c, _, err, _ = _where((H("active", "context", "pulled"), N(["parked"], "finished"),
                           N(["pulled"], "none")))
    assert c == 0
    c, _, err, _ = _where((H("active", "context", "pulled"), H(), S()))
    assert c == 7
    assert err.split("\n")[1:] == [
        "  lap: has it (active, context, pulled)",
        "  nuc: has it (pulled)",
        "  desk: no answer (ssh exit 255: down)", ""]
    c, _, err, _ = _where((N(), N(["parked"], "finished"), N(["pulled"], "none")))
    assert c == 7
    assert err.split("\n")[1:] == [
        "  lap: does not have it",
        "  nuc: does not have it (named in parked, but its checklist is finished)",
        "  desk: does not have it (named in pulled, but it has no checklist)", ""]


def test_where_sshless_entry_is_noted_not_warned():
    nossh = S("not reachable from here (its [hosts] entry has no ssh)")
    c, out, err, idx = _where((H(), N(), nossh), modes=("local", "ssh", "none"))
    assert (c, idx, err) == (0, 0, "")
    assert out == ("launch: lap has Issue-42 (pulled); launching there\n"
                   "launch: note: desk was not asked (its [hosts] entry has no ssh)\n")
    c, _, err, _ = _where((N(), N(), nossh), modes=("local", "ssh", "none"))
    assert c == 6
    assert "  desk: no answer (not reachable from here (its [hosts] entry has no ssh))" in err


def _cli_where(tmp_path, answers, host="-", need=None):
    (tmp_path / "hosts.tsv").write_text(
        "P\tssh\nH\tlap\tlocal\t-\nH\tnuc\tssh\tnuc\nH\tdesk\tssh\tdesk\n")
    for i, (rc, out) in enumerate(answers):
        (tmp_path / ("%d.out" % i)).write_bytes(out)
        (tmp_path / ("%d.err" % i)).write_bytes(b"")
        if rc is not None:
            (tmp_path / ("%d.rc" % i)).write_text("%d\n" % rc)
    return subprocess.run([sys.executable, str(START), "where", str(tmp_path), "devagent", "42",
                           "Issue-42", host, "20"] + ([] if need is None else [need]),
                          capture_output=True, text=True)


def test_cli_where_writes_index(tmp_path):
    p = _cli_where(tmp_path, [(0, AHDR + _ask_line(places=[])), (0, AHDR + _ask_line()),
                              (0, AHDR + _ask_line(places=[]))])
    assert (p.returncode, p.stderr) == (0, "")
    assert p.stdout == "launch: nuc has Issue-42 (pulled); launching there\n"
    assert (tmp_path / "where.idx").read_bytes() == b"1\n"   # never CRLF (review C1)
    (tmp_path / "where.idx").unlink()
    (tmp_path / "2.rc").unlink()
    p = _cli_where(tmp_path, [(0, AHDR + _ask_line(places=[])), (0, AHDR + _ask_line(places=[])),
                              (None, b"")])   # a missing rc reads 1
    assert p.returncode == 6
    assert "  desk: no answer (could not run launch's locator (exit 1: (no message))" in p.stderr
    assert not (tmp_path / "where.idx").exists()


def test_cli_where_bad_argv_exits_1(tmp_path):
    for argv in (["where"], ["where", str(tmp_path), "devagent", "42", "Issue-42", "-"],
                 ["where", str(tmp_path), "devagent", "42", "Issue-42", "-", "x"]):
        p = subprocess.run([sys.executable, str(START)] + argv, capture_output=True)
        assert p.returncode == 1, argv


def test_review_a_malformed_answer_is_one_machines_no_answer():
    """#1155 review: a non-string reason or too-deep JSON never crashes the decision."""
    assert LS.ask_reading("ssh", 0, AHDR + _ask_line(reason=[]), b"", 20) == (
        "silent", "unexpected answer []")
    deep = b"[" * 100000 + b"]" * 100000
    assert LS._last_json([("{\"v\": " + deep.decode() + "}")]) is None
    o, e, code = LS.render("nuc", "ssh", "nuc", 0, AHDR + _ask_line(mode=None, reason={}),
                           b"", 90)
    assert (o, code) == ("", 6) and "unexpected answer {}" in e


def test_redteam_target_text_is_capped():
    line = (json.dumps(LS.result("config", project="devagent", issue="Issue-42", mode="ask",
                                 detail="x" * 5000)) + "\n").encode()
    kind, reason = LS.ask_reading("ssh", 0, AHDR + line, b"", 20)
    assert kind == "silent"
    assert reason == "its config is unusable (%s)" % ("x" * LS.ASK_TEXT_MAX)


def test_review_a_finished_issue_no_place_names_says_finished():
    assert LS._machine_line("nuc", ("not", ([], "finished"))) == (
        "  nuc: does not have it (its checklist is finished)")
    assert LS._machine_line("nuc", ("not", ([], "none"))) == "  nuc: does not have it"


def test_render_rejects_ask_answers():
    o, e, code = LS.render("nuc", "ssh", "nuc", 0, AHDR + _ask_line(), b"", 90)
    assert (o, code) == ("", 6)
    assert e == ("launch: launch-target failed on nuc (devagent 4.2.0, exit 0): unexpected "
                 "answer asked\n")


def test_cli_where_failed_index_write_prints_no_go_ahead(tmp_path):
    """Review I2: the index is written before any go-ahead line."""
    (tmp_path / "where.idx").mkdir()
    p = _cli_where(tmp_path, [(0, AHDR + _ask_line(places=[])), (0, AHDR + _ask_line()),
                              (0, AHDR + _ask_line(places=[]))])
    assert p.returncode == 1
    assert p.stdout == ""


# ---- #1156: the issue's platform in the launching machine's WBS.md ------------

WP = LS._wbs_parser()
SOURCES = [{"prefix": "Issue-", "backend": "github", "keyprefix": ""}]


def _wbs(tmp_path, *rows):
    """A WBS.md whose rows start on line 3."""
    f = tmp_path / "WBS.md"
    f.write_text("# devagent WBS\n\n" + "".join(r + "\n" for r in rows), encoding="utf-8")
    return str(f)


def _wp(path):
    return LS.wbs_platform(path, "devagent", "Issue-42", SOURCES)


def test_wbs_platform_absent_bare_and_one_entry_list(tmp_path):
    assert _wp(_wbs(tmp_path, "- [ ] T {issue: Issue-42}")) == ("any",)
    assert _wp(_wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: linux}")) == ("need", "linux")
    assert _wp(_wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: [linux]}")) == ("need", "linux")


def test_wbs_platform_two_or_more_refuse_by_hand(tmp_path):
    assert _wp(_wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: [windows, linux]}")) == (
        "refuse", "Issue-42 needs a run on windows and linux, so nothing was started; "
                  "run it by hand")
    assert _wp(_wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: [windows, linux, macos]}")) == (
        "refuse", "Issue-42 needs a run on windows, linux and macos, so nothing was started; "
                  "run it by hand")


def test_wbs_platform_malformed_uses_1146_text(tmp_path):
    path = _wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: Linux}")
    want = "%s line 3: %s; nothing was started" % (path, WP.PLATFORM_WARNING.format("Linux"))
    assert _wp(path) == ("refuse", want)
    assert want == ("%s line 3: platform 'Linux' is not windows, linux or macos, or a [list] "
                    "of distinct ones; nothing was started" % path)
    for value, shown in (("[windows, windows]", "[windows, windows]"), ("ubuntu", "ubuntu")):
        path = _wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: %s}" % value)
        assert _wp(path) == ("refuse", "%s line 3: %s; nothing was started"
                             % (path, WP.PLATFORM_WARNING.format(shown)))


def test_wbs_platform_missing_inputs_warn(tmp_path):
    assert LS.wbs_platform("-", "devagent", "Issue-42", SOURCES) == (
        "warn", "devdoc_dir is not set for devagent on this machine, so Issue-42's platform "
                "is not checked")
    missing = str(tmp_path / "nope" / "WBS.md")
    assert _wp(missing) == ("warn", "no WBS.md at %s, so Issue-42's platform is not checked"
                            % missing)
    path = _wbs(tmp_path, "- [ ] T {issue: Issue-9, platform: windows}")
    assert _wp(path) == ("warn", "no row of %s names Issue-42, so its platform is not checked"
                         % path)


def test_wbs_platform_unreadable_refuses(tmp_path):
    d = tmp_path / "dir" / "WBS.md"
    d.mkdir(parents=True)
    kind, text = _wp(str(d))
    assert kind == "refuse"
    assert text.startswith("cannot read %s (" % d)
    assert text.endswith("), so nothing was started; Issue-42's platform cannot be checked")
    bad = tmp_path / "bad"
    bad.mkdir()
    (bad / "WBS.md").write_bytes(b"\xff")
    assert _wp(str(bad / "WBS.md")) == (
        "refuse", "cannot read %s (not UTF-8), so nothing was started; Issue-42's platform "
                  "cannot be checked" % (bad / "WBS.md"))
    if os.geteuid() == 0:
        pytest.skip("root reads through a chmod a-x folder")
    locked = tmp_path / "locked"
    locked.mkdir()
    (locked / "WBS.md").write_text("# t\n")
    locked.chmod(0o600)
    try:
        kind, text = _wp(str(locked / "WBS.md"))
    finally:
        locked.chmod(0o700)
    assert kind == "refuse"
    assert text.startswith("cannot read %s (" % (locked / "WBS.md"))


def test_wbs_platform_meta_unreadable(tmp_path):
    path = _wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: linux, macos}")
    msg = WP.diagnose_text(open(path).read())["meta_problems"][0][2]
    assert msg == "'macos' has no ':' and is dropped"
    assert _wp(path) == ("refuse", "%s line 3: %s; nothing was started" % (path, msg))
    path = _wbs(tmp_path, "- [ ] T {issue: Issue-42 platform: linux}")
    assert _wp(path) == ("warn", "no row of %s names Issue-42, so its platform is not checked "
                                 "(lines 3 have unreadable metadata)" % path)


def test_wbs_platform_parser_stderr_is_captured(tmp_path, capsys):
    path = _wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: linux}", "```", "text")
    assert _wp(path) == ("need", "linux")
    assert capsys.readouterr().err == ""


def test_wbs_platform_sanitizes_path(tmp_path):
    d = tmp_path / "a\x1bb"
    d.mkdir()
    kind, text = _wp(str(d / "WBS.md"))
    assert kind == "warn"
    assert "a?b" in text and "\x1b" not in text


def test_wbs_platform_rows(tmp_path):
    row = "- [ ] T {issue: Issue-42%s}"
    assert _wp(_wbs(tmp_path, row % ", platform: linux", row % ", platform: [linux]")) == (
        "need", "linux")
    path = _wbs(tmp_path, row % ", platform: linux", row % "")
    assert _wp(path) == ("refuse", "rows of %s that name Issue-42 disagree on platform "
                                   "(lines 3 and 4), so nothing was started; keep one row" % path)
    assert _wp(_wbs(tmp_path, "- [ ] Group {issue: Issue-42, platform: macos}",
                    "  - [ ] Child {issue: Issue-7}")) == ("need", "macos")
    assert _wp(_wbs(tmp_path, "- [ ] T {issue: Issue-420, platform: linux}"))[0] == "warn"
    path = _wbs(tmp_path, row % ", platform: [linux, windows]",
                row % ", platform: [windows, linux]")
    assert _wp(path)[0] == "refuse" and "run it by hand" in _wp(path)[1]
    path = _wbs(tmp_path, row % ", platform: linux", row % ", platform: linux",
                row % ", platform: macos")
    assert _wp(path) == ("refuse", "rows of %s that name Issue-42 disagree on platform "
                                   "(lines 3 and 5), so nothing was started; keep one row" % path)
    assert _wp(_wbs(tmp_path, "- [ ] T {issue: Issue-9, platform: Linux}",
                    row % ", platform: linux")) == ("need", "linux")


def _platform_cli(*args):
    return subprocess.run([sys.executable, str(START), "platform", *args], capture_output=True,
                          env=dict(os.environ, LAUNCH_WBS_ORIGIN_BACKEND="github",
                                   LAUNCH_WBS_ORIGIN_REPO="acme/devagent",
                                   LAUNCH_WBS_ORIGIN_PREFIX="Issue-"))


def test_platform_cli_lines_and_exits(tmp_path):
    p = _platform_cli(_wbs(tmp_path, "- [ ] T {issue: Issue-42}"), "devagent", "Issue-42")
    assert (p.returncode, p.stdout, p.stderr) == (0, b"any\n", b"")
    p = _platform_cli(_wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: linux}"),
                      "devagent", "Issue-42")
    assert (p.returncode, p.stdout, p.stderr) == (0, b"need linux\n", b"")
    p = _platform_cli("-", "devagent", "Issue-42")
    assert p.returncode == 0 and p.stdout.startswith(b"warn devdoc_dir is not set")
    assert p.stdout.endswith(b"checked\n") and p.stdout.count(b"\n") == 1
    p = _platform_cli(_wbs(tmp_path, "- [ ] T {issue: Issue-42, platform: [windows, linux]}"),
                      "devagent", "Issue-42")
    assert (p.returncode, p.stdout) == (2, b"")
    assert p.stderr == (b"launch: Issue-42 needs a run on windows and linux, so nothing was "
                        b"started; run it by hand\n")
    p = _platform_cli("-", "devagent")
    assert (p.returncode, p.stdout) == (1, b"")
    assert p.stderr.startswith(b"usage: ")


# ---- #1156: deciding on the chosen machine ------------------------------------

def test_platform_refusal_match_and_mismatch():
    assert LS.platform_refusal("Issue-42", "linux", "nuc", "Linux") is None
    assert LS.platform_refusal("Issue-42", "macos", "nuc", "Linux") == (
        7, "Issue-42 needs macos; nuc is linux, so nothing was started")
    assert LS.platform_refusal("Issue-42", "windows", "nuc", "MSYS_NT-10.0") is None


def test_platform_refusal_unmapped():
    for token, shown in (("FreeBSD", "FreeBSD"), ("(unknown)", "(unknown)"), ("", "(unknown)")):
        assert LS.platform_refusal("Issue-42", "linux", "nuc", token) == (
            7, "Issue-42 needs linux; nuc is not windows, linux or macos (uname -s: %s), so "
               "nothing was started" % shown)


def test_platform_refusal_no_os():
    assert LS.platform_refusal("Issue-42", "linux", "nuc", None) == (
        6, "Issue-42 needs linux; nuc does not report its platform, so nothing was started; "
           "update devagent there")


def test_platform_refusal_hostile_os():
    code, text = LS.platform_refusal("Issue-42", "linux", "nuc", "Free\x1bBSD\x07")
    assert code == 7 and "(uname -s: Free?BSD?)" in text
    code, text = LS.platform_refusal("Issue-42", "linux", "nuc", "B" * 5000)
    assert code == 7 and "(uname -s: %s)" % ("B" * LS.ASK_TEXT_MAX) in text


def _three(os_value="Linux"):
    over = {} if os_value is None else {"os": os_value}
    return [(0, AHDR + _ask_line(places=[], **over)), (0, AHDR + _ask_line(**over)),
            (0, AHDR + _ask_line(places=[], **over))]


def test_cli_where_platform_refusal_writes_no_idx(tmp_path):
    p = _cli_where(tmp_path, _three(), need="macos")
    assert (p.returncode, p.stdout) == (7, "")
    assert p.stderr == ("launch: Issue-42 needs macos; nuc is linux, so nothing was started\n"
                        "  lap: does not have it\n  nuc: has it (pulled)\n"
                        "  desk: does not have it\n")
    assert not (tmp_path / "where.idx").exists()
    p = _cli_where(tmp_path, _three(), need="linux")
    assert (p.returncode, p.stderr) == (0, "")
    assert p.stdout == "launch: nuc has Issue-42 (pulled); launching there\n"
    assert (tmp_path / "where.idx").read_bytes() == b"1\n"
    (tmp_path / "where.idx").unlink()
    p = _cli_where(tmp_path, _three(None), need="linux")
    assert (p.returncode, p.stdout) == (6, "")
    assert p.stderr.startswith("launch: Issue-42 needs linux; nuc does not report its "
                               "platform, so nothing was started; update devagent there\n")
    assert not (tmp_path / "where.idx").exists()
    p = _cli_where(tmp_path, _three(None), need="-")
    assert p.returncode == 0 and (tmp_path / "where.idx").exists()


def test_cli_where_platform_named_host(tmp_path):
    p = _cli_where(tmp_path, [(0, AHDR + _ask_line(places=[], os="Linux"))] * 3,
                   host="desk", need="windows")
    assert (p.returncode, p.stdout) == (7, "")
    assert p.stderr.startswith("launch: Issue-42 needs windows; desk is linux, so nothing "
                               "was started\n")


def test_cli_where_need_argv(tmp_path):
    for need in ("Linux", "bsd", ""):
        p = _cli_where(tmp_path, _three(), need=need)
        assert p.returncode == 1, need
        assert p.stderr.startswith("usage: ")
    p = _cli_where(tmp_path, _three())
    assert p.returncode == 0


# #1156 redmr: launch runs this module on every machine, and the README supports
# python 3.8. functools.cache is 3.9+, and a module-level use fails the import
# itself, so every launch and every ask would crash there. ast.parse's
# feature_version checks grammar only, so pin the name in the launch path.
LAUNCH_PATH_MODULES = ("launch_start.py", "hosts.py", "launch_table.py",
                       "_toml.py", "wbs-parser.py", "wbs-tracker.py")


@pytest.mark.parametrize("name", LAUNCH_PATH_MODULES)
def test_launch_path_has_no_functools_cache(name):
    text = (REPO / "scripts" / "lib" / name).read_text(encoding="utf-8")
    hits = [n for n, line in enumerate(text.splitlines(), 1)
            if re.search(r"\bfunctools\.cache\b", line)]
    assert hits == [], f"{name} lines {hits}: use functools.lru_cache(maxsize=None) (3.8)"
