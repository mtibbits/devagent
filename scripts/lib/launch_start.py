#!/usr/bin/env python3
"""The rules and text of /devagent:launch <project> <issue> [<host>] (#1154, #1155).

    launch_start.py sanitize <text>
    launch_start.py header <plugin-root>
    launch_start.py result <reason> [key=value ...]
    launch_start.py ask <project> <issue-id> <state> <glyph|none> <os>
    launch_start.py decide <dir> <project> <n> <issue-id> <state> <glyph|none>
                           <agents-rc> <source_dir> <worktree-root|->
    launch_start.py confirm <dir> <bg-rc> <poll-rc> <more|last>
    launch_start.py render <host> <local|ssh> <dest|-> <rc> <out> <err> <secs>
    launch_start.py where <dir> <project> <n> <issue-id> <host|-> <secs> [<need|->]
    launch_start.py platform <wbs-path|-> <project> <issue-id>

result prints one D8 line. ask (#1155) prints the ask's one line: the places in
the state file that name the issue and the checklist's state, or a refusal; it
writes and starts nothing. decide reads <dir>/agents.1.{out,err}; it prints a
refusal's D8 line, or writes <dir>/plan.json and <dir>/argv (the claude argv,
NUL-separated) and prints nothing. confirm reads plan.json, agents.1.out (the
ids listed before the start), bg.{out,err} and poll.out; it prints the D8 line
once the start is decided, else nothing (poll again). render prints the
launcher's lines for one target answer and exits D7: 0 started (stdout), 2-8
refused or failed (stderr). where (#1155) reads <dir>/hosts.tsv and each
machine's ask answer <dir>/<i>.{out,err,rc}, and either writes the chosen
index to <dir>/where.idx and prints the go-ahead lines (exit 0), or refuses
(6 when a missing answer decided it, 7 when the answers did; stderr). With
<need>, a platform value (#1156), where also refuses a chosen machine whose
answer's `os` is not that platform (7), or carries no `os` (6), writing no
where.idx. platform (#1156) reads the issue's `platform` from this machine's
WBS.md (`-`: devdoc_dir is not set), with the origin source from the env words
LAUNCH_WBS_ORIGIN_{BACKEND,REPO,PREFIX}; it prints one line, `any`, `need <p>`
or `warn <text>` (exit 0), or refuses with `launch: <text>` on stderr (exit 2).

Exits: 0; 2 bad argv; 1 a crash. render's, where's and platform's own bad argv is 1,
never 2, so it cannot pass for D7's 2 or platform's refusal. The decisions are imPlan D4-D9 and Task 1; the
control-character class is hosts.py's sanitize().
"""

import contextlib
import functools
import importlib.util
import io
import json
import os
import re
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, os.path.join(_HERE, filename))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


_hosts = _load("_launch_start_hosts", "hosts.py")
_table = _load("_launch_start_table", "launch_table.py")
sanitize = _hosts.sanitize
_str = _table._str
_last_line = _table._last_line   # of bytes
ID_RE = _table.ID_RE
NO_ID = _table.NO_ID

USAGE = ("usage: launch_start.py sanitize|header|result|ask|where|platform|decide|confirm|"
         "render ...")

# D8: every reason the target answers, its exit code (D7) and the keys it needs.
CODES = {
    "started": 0, "busy": 7, "finished": 7, "config": 6, "bad-issue-id": 6,
    "not-configured": 6, "no-origin": 6, "state-unreadable": 6, "agents-unreadable": 6,
    "windows": 6, "untrusted": 8, "bg-error": 8, "not-listed": 8, "listed-failed": 8}
REQUIRED = {
    "started": ("name", "id", "first", "folder", "output"),
    "busy": ("sessions",),
    "state-unreadable": ("path", "detail"),
    "untrusted": ("folder", "name", "output", "detail"),
    "bg-error": ("name", "output", "detail", "rc"),
    "not-listed": ("name", "output", "detail"),
    "listed-failed": ("name", "output", "detail"),
}
SESSION_KEYS = ("kind", "id", "name", "state", "status", "sessionId")
NOT_BUSY_STATES = ("done", "stopped")
TRUST_RE = re.compile(r"Workspace not trusted")
HEADER = "devagent-launch v1 "
OUTPUT_MAX = 400
TIMED_OUT = (124, 137)   # timeout(1)'s exits: the timer fired
MAY_HAVE_STARTED = "a session may have started there, so check /devagent:launch --list"


# #1155: the state-file places that name an issue, in the ask answer's order.
PLACES = ("active", "parked", "context", "pulled")


class Unreadable(Exception):
    """The state file exists but cannot be read as TOML."""


def result(reason, **keys):
    """The D8 dict for <reason>. KeyError for an unknown reason or a missing key."""
    code = CODES[reason]
    for k in REQUIRED.get(reason, ("detail",)):
        if k not in keys:
            raise KeyError(k)
    out = {"v": 1, "result": "started" if code == 0 else "refused" if code in (6, 7) else "failed",
           "code": code, "reason": reason}
    out.update(keys)
    return out


# ---- tree containment and the busy rule --------------------------------------

def _parts(path):
    return [p for p in os.path.realpath(path).split("/") if p]


def in_tree(cwd, roots):
    """True when <cwd> is a root or under one, by whole path parts."""
    have = _parts(cwd)
    for root in roots:
        if not root:
            continue
        want = _parts(root)
        if want and have[:len(want)] == want:
            return True
    return False


def busy(rec):
    """F1 (operator, 2026-12-03): interactive always; background when its pid key
    is present and non-null, or its state is not done/stopped (unknown or missing
    fails closed). No liveness probe."""
    if rec.get("kind") != "background":
        return True
    return rec.get("pid") is not None or rec.get("state") not in NOT_BUSY_STATES


def blocking(records, roots):
    return [r for r in records
            if isinstance(r.get("cwd"), str) and in_tree(r["cwd"], roots) and busy(r)]


def busy_line(rec, reach):
    """One session in the busy refusal; <reach> is "ssh <dest>, then " or ""."""
    if rec.get("kind") == "interactive":
        status = sanitize(_str(rec.get("status")) or "?")
        name, sid = _str(rec.get("name")), _str(rec.get("sessionId"))
        if name is not None:
            who = 'interactive "%s" (%s)' % (sanitize(name), status)
        elif sid is not None:
            who = "interactive %s (%s)" % (sanitize(sid[:8]), status)
        else:
            who = "interactive (%s)" % status
        return who + ": close it, or launch for another machine"
    id_ = _str(rec.get("id"))
    state = _str(rec.get("state"))
    head = "background %s (%s): " % (sanitize(id_) if id_ is not None else "?",
                                     sanitize(state) if state is not None else "?")
    if id_ is None or not re.fullmatch(ID_RE, id_):
        return head + NO_ID
    if state == "failed":
        return head + "remove it with %sclaude rm %s" % (reach, id_)
    return head + "to continue it, %sclaude attach %s; to end it, %sclaude stop %s" % (
        reach, id_, reach, id_)


# ---- the state file and the first command ------------------------------------

def state_facts(path, issue_id):
    """The PLACES that name <issue_id>, in PLACES order; [] when there is no file."""
    try:
        os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        return []
    except OSError as e:  # EACCES on the folder: unreadable, never "not held"
        raise Unreadable(str(e))
    try:
        toml = _load("_launch_start_toml", "_toml.py")
    except ImportError:  # _toml.py imports tomllib (or tomli) at load
        raise Unreadable("no TOML parser")
    try:
        import pathlib
        data = toml._load(pathlib.Path(path), retry=True)
    except Exception as e:  # OSError (a directory included) or any parse failure
        raise Unreadable(str(e))
    if not isinstance(data, dict):
        raise Unreadable("not a table")
    parked = data.get("parked")
    context = data.get("context")
    pulled = data.get("pulled")
    named = (data.get("active_issue") == issue_id,
             isinstance(parked, dict) and issue_id in parked,
             isinstance(context, dict) and issue_id in context,
             isinstance(pulled, dict) and issue_id in pulled)
    return [p for p, f in zip(PLACES, named) if f]


def checklist_state(glyph):
    """#1155: "none" (no checklist file), "finished" (cleanup [x]) or "open"; a
    checklist with no cleanup row reads open."""
    if glyph is None:
        return "none"
    return "finished" if glyph == "x" else "open"


def has_issue(places, checklist):
    """#1155: a machine has the issue when a place names it and its checklist is open."""
    return bool(places) and checklist == "open"


def first_command(project, n, issue_id, places, glyph):
    """The first command, or "finished". <glyph> is the active block's cleanup
    glyph, "-" when the checklist has no cleanup row, None when there is no
    checklist file."""
    checklist = checklist_state(glyph)
    if checklist == "finished":
        return "finished"
    if not has_issue(places, checklist):
        return "/devagent:pull %s %s --origin" % (project, n)
    if "parked" in places:
        return "/devagent:resume %s %s" % (project, issue_id)
    return "/devagent:next %s --auto" % project


def ask_answer(project, issue_id, state, glyph, os_token):
    """#1155 D3: the ask's answer, from raw facts; the launcher applies has_issue.
    <os_token> is this machine's `uname -s`, cleaned by platform.sh's
    _platform_token (#1156); a refusal does not carry it."""
    keys = dict(project=project, issue=issue_id, mode="ask")
    try:
        places = state_facts(state, issue_id)
    except Unreadable as e:
        return result("state-unreadable", path=state, detail=str(e), **keys)
    return {"v": 1, "mode": "ask", "result": "asked", "code": 0, "reason": "asked",
            "project": project, "issue": issue_id,
            "places": places,
            "checklist": checklist_state(glyph),
            "os": os_token}


# ---- the prompt and the argv (D5, D6) ------------------------------------------

def prompt(project, issue_id, first):
    return (
        "This background session works on {p} {i} for devagent. First run printenv "
        "DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE; if it does not print {p} and {i}, "
        "stop and report that the pin is missing, without running any devagent command. "
        "Otherwise run {f} now, then keep chaining with /devagent:next {p} --auto until "
        "devagent itself stops: at a phase break, at a STUCK step, or at a question for the "
        "operator. Follow devagent's gates. Do not edit devagent's config. Worktree "
        "preference: work in place in {i}'s recorded tree, which is the worktree_path "
        "devagent records for it, else the project's source_dir; do not create or enter any "
        "other worktree (no EnterWorktree, no git worktree add). Do not merge, push or open "
        "a pull request outside devagent's own steps.").format(p=project, i=issue_id, f=first)


def session_name(project, n):
    return "%s-%s" % (project, n)


def claude_argv(project, n, issue_id, text):
    # bgIsolation "none": Claude Code 2.1.346 and later refuse a background session's
    # edits in a shared checkout until it enters a worktree. At launch time the busy
    # check keeps every other session out of the tree, so the launched session works
    # in place, as its prompt says. Measured on 2.1.347 and 2.1.348 (#1154, Task 7).
    pin = json.dumps({"env": {"DEVAGENT_ACTIVE_PROJECT": project,
                              "DEVAGENT_ACTIVE_ISSUE": issue_id},
                      "worktree": {"bgIsolation": "none"}}, separators=(",", ":"))
    return ["claude", "--bg", "-n", session_name(project, n), "--settings", pin, "--", text]


# ---- confirmation ---------------------------------------------------------------

def confirm(before_ids, records, name):
    """The record named <name> whose id was not listed before the start, or None."""
    for rec in records:
        id_ = rec.get("id")
        if rec.get("name") == name and isinstance(id_, str) and id_ not in before_ids:
            return rec
    return None


def confirm_result(plan, before_ids, records, bg_rc, bg_out, bg_err, last):
    """The D8 dict once decided, else None (poll again). <records> is None when
    the agents call failed."""
    output = bg_out + bg_err
    name = plan["name"]
    if TRUST_RE.search(output):
        return result("untrusted", project=plan["project"], issue=plan["issue"],
                      folder=plan["folder"], name=name, output=output, detail="-")
    rec = confirm(before_ids, records, name) if records is not None else None
    common = dict(project=plan["project"], issue=plan["issue"], name=name, output=output)
    if rec is not None:
        if rec.get("state") == "failed":
            return result("listed-failed", detail="-", **common)
        detail = "-" if bg_rc == 0 else "claude --bg exited %d" % bg_rc
        return result("started", id=rec["id"], first=plan["first"], folder=plan["folder"],
                      detail=detail, **common)
    if bg_rc in TIMED_OUT and not last:
        return None   # the start's own cap fired: it may still appear, so keep polling
    if records is None and not last:
        return None   # the list is unknown, not empty: a listed record still wins
    if bg_rc != 0:
        return result("bg-error", detail="-", rc=bg_rc, **common)
    if last:
        return result("not-listed", detail="-", **common)
    return None


def records_of(out):
    """The session list from `claude agents --json --all` bytes, or None."""
    try:
        data = json.loads(out.decode("utf-8", errors="replace"))
    except Exception:
        return None
    if not isinstance(data, list) or not all(isinstance(r, dict) for r in data):
        return None
    return data


def decide(d, project, n, issue_id, state, glyph, agents_rc, source_dir, wt_root):
    """A refusal's D8 dict, or None after writing plan.json and argv."""
    keys = dict(project=project, issue=issue_id)
    try:
        places = state_facts(state, issue_id)
    except Unreadable as e:
        return result("state-unreadable", path=state, detail=str(e), **keys)
    first = first_command(project, n, issue_id, places, glyph)
    if first == "finished":
        return result("finished", detail="cleanup [x]", **keys)
    out = _read(os.path.join(d, "agents.1.out"))
    err = _read(os.path.join(d, "agents.1.err"))
    records = records_of(out) if agents_rc == 0 else None
    if records is None:
        detail = ("claude exit %d: %s" % (agents_rc, _last_line(err)) if agents_rc != 0
                  else "unreadable output")
        return result("agents-unreadable", detail=detail, **keys)
    found = blocking(records, [source_dir, wt_root])
    if found:
        sessions = [{k: r[k] for k in SESSION_KEYS if isinstance(r.get(k), str)} for r in found]
        return result("busy", sessions=sessions, **keys)
    name = session_name(project, n)
    with open(os.path.join(d, "plan.json"), "w", encoding="utf-8") as fh:
        json.dump({"project": project, "issue": issue_id, "name": name, "first": first,
                   "folder": source_dir}, fh)
    with open(os.path.join(d, "argv"), "wb") as fh:
        for a in claude_argv(project, n, issue_id, prompt(project, issue_id, first)):
            fh.write(a.encode("utf-8") + b"\0")
    return None


# ---- render (the launcher's lines and exit, D7) ---------------------------------

def _header_of(lines):
    """The locator header's "<version> <path>", or None."""
    return next((l.rstrip("\r")[len(HEADER):] for l in lines if l.startswith(HEADER)), None)


def _last_json(lines):
    """The last line starting "{", parsed; None when it does not parse."""
    for l in reversed(lines):
        if l.startswith("{"):
            try:
                return json.loads(l)
            except (ValueError, RecursionError):   # RecursionError: nesting too deep
                return None
    return None


def _shown_output(text):
    lines = [l.rstrip("\r") for l in text.split("\n") if l.strip()]
    return sanitize(" / ".join(lines))[:OUTPUT_MAX]


def _s(x):
    return sanitize(x) if isinstance(x, str) else "?"


def _cap(x):
    """_s, cut to ASK_TEXT_MAX: every machine's text, and every WBS.md text,
    reaches every launch, so each value stays short."""
    return _s(x)[:ASK_TEXT_MAX]


def _target_outcome(mode, rc, out, err):
    """The transport checks render and ask_reading share, in order, on one target
    call: (kind, version, path, answer, last stderr line). <kind> is "ok" or one of
    timeout, ssh, locator, not-installed, no-target, dropped, failed, newer."""
    last = _last_line(err)
    if rc in TIMED_OUT:
        return "timeout", None, None, None, last
    lines = out.decode("utf-8", errors="replace").split("\n")
    header = _header_of(lines)
    if header is None:
        return ("ssh" if mode == "ssh" and rc == 255 else "locator"), None, None, None, last
    version, _, path = header.partition(" ")
    version, path = sanitize(version) or "?", sanitize(path) or "?"
    if version == "-":
        return "not-installed", version, path, None, last
    if rc == 127:
        return "no-target", version, path, None, last
    if mode == "ssh" and rc == 255:
        return "dropped", version, path, None, last
    answer = _last_json(lines)
    if rc != 0 or not isinstance(answer, dict):
        return "failed", version, path, None, last
    v = answer.get("v")
    if isinstance(v, int) and not isinstance(v, bool) and v > 1:
        return "newer", version, path, answer, last
    return "ok", version, path, answer, last


def render(host, mode, dest, rc, out, err, secs):
    """(stdout text, stderr text, exit code) for one target answer."""
    h = sanitize(host)

    def fail(line, code=6):
        return "", "launch: " + line + "\n", code

    kind, version, path, answer, last = _target_outcome(mode, rc, out, err)
    if kind != "ok":
        return fail({
            "timeout": "%s gave no answer within %d s; %s" % (h, secs, MAY_HAVE_STARTED),
            "ssh": "ssh to %s failed (exit %d): %s" % (h, rc, last),
            "locator": "%s could not run launch's locator (exit %d: %s); it needs python3 and "
                       "devagent there" % (h, rc, last),
            "not-installed": "devagent is not installed on %s (no devagent entry in its "
                             "installed_plugins.json)" % h,
            "no-target": "devagent %s at %s on %s has no launch-target.sh; update devagent "
                         "there" % (version, path, h),
            "dropped": "ssh to %s dropped after devagent %s answered (exit %d): %s; %s"
                       % (h, version, rc, last, MAY_HAVE_STARTED),
            "failed": "launch-target failed on %s (devagent %s, exit %d): %s"
                      % (h, version, rc, last),
            "newer": "%s runs a newer devagent (%s, answer v%s); update devagent on this "
                     "machine" % (h, version, answer and answer.get("v")),
        }[kind])
    v = answer.get("v")
    reason = answer.get("reason")
    if (v != 1 or not isinstance(reason, str) or reason not in CODES
            or any(k not in answer for k in REQUIRED.get(reason, ()))):
        return fail("launch-target failed on %s (devagent %s, exit %d): unexpected answer %s"
                    % (h, version, rc, sanitize(str(reason))[:40]))
    code = CODES[reason]
    reach = "" if mode == "local" else "ssh %s, then " % dest
    project, issue = _s(answer.get("project")), _s(answer.get("issue"))
    name, output = _s(answer.get("name")), _shown_output(_str(answer.get("output")) or "")
    detail = _s(answer.get("detail"))
    if reason == "started":
        id_ = answer["id"] if isinstance(answer.get("id"), str) else ""
        if re.fullmatch(ID_RE, id_):
            how = ("claude attach %s" % id_ if mode == "local"
                   else "ssh %s, then on that machine: claude attach %s" % (dest, id_))
        else:
            how = NO_ID
        return ("launch: started %s on %s\n  id:     %s\n  first:  %s\n  reach:  %s\n"
                % (name, h, _s(answer.get("id")), _s(answer.get("first")), how), "", 0)
    messages = {
        "finished": "the checklist on %s shows %s finished" % (h, issue),
        "config": "the config of devagent %s on %s is unusable (%s); fix it there"
                  % (version, h, detail),
        "bad-issue-id": "on %s, '%s' is not a usable issue id (%s)" % (h, issue, detail),
        "not-configured": "project '%s' is not configured on %s" % (project, h),
        "no-origin": "project '%s' has no origin issue source on %s" % (project, h),
        "state-unreadable": "devagent %s on %s cannot read its state file %s"
                            % (version, h, _s(answer.get("path"))),
        "agents-unreadable": "devagent %s cannot list the sessions on %s (%s), so nothing "
                             "was started" % (version, h, detail),
        "windows": "%s runs Windows, where launch does not start background sessions yet; "
                   "start one there by hand" % h,
        "untrusted": "Claude Code on %s does not trust %s; on %s, run claude in that folder "
                     "once and accept the trust prompt, then launch again"
                     % (h, _s(answer.get("folder")), h),
        "bg-error": ("claude --bg on %s gave no answer within its start time; %s"
                     % (h, MAY_HAVE_STARTED) if answer.get("rc") in TIMED_OUT
                     else "claude --bg on %s exited %s; it printed: %s"
                     % (h, _s(str(answer.get("rc"))), output)),
        "not-listed": "the new session %s did not appear in %s's session list; claude --bg "
                      "printed: %s" % (name, h, output),
        "listed-failed": "the new session %s on %s failed; claude --bg printed: %s"
                         % (name, h, output),
    }
    if reason == "busy":
        sessions = answer.get("sessions")
        sessions = [s for s in sessions if isinstance(s, dict)] if isinstance(sessions, list) else []
        line = "%s already has a session in %s's tree, so nothing was started: %s" % (
            h, project, " | ".join(busy_line(s, reach) for s in sessions))
        return fail(line, code)
    return fail(messages[reason], code)


# ---- #1155: which machine has the issue (the ask) -------------------------------

NO_SSH = "not reachable from here (its [hosts] entry has no ssh)"
CHECKLISTS = ("none", "open", "finished")
ASK_TEXT_MAX = 200


def ask_reading(mode, rc, out, err, secs):
    """("has"|"not", (places, checklist)) or ("silent", reason) for one machine's
    ask (its mode, exit, stdout and stderr bytes)."""
    def silent(reason):
        return "silent", reason

    if mode == "none":
        return silent(NO_SSH)
    kind, version, path, answer, last = _target_outcome(mode, rc, out, err)
    if kind != "ok":
        return silent({
            "timeout": "no answer within %d s" % secs,
            "ssh": "ssh exit 255: %s" % last,
            "locator": "could not run launch's locator (exit %d: %s); it needs python3 and "
                       "devagent there" % (rc, last),
            "not-installed": "devagent is not installed there",
            "no-target": "devagent %s at %s has no launch-target.sh; update devagent there"
                         % (version, path),
            "dropped": "ssh dropped after devagent %s answered (exit 255): %s" % (version, last),
            "failed": "launch-target failed (devagent %s, exit %d): %s" % (version, rc, last),
            "newer": "it runs a newer devagent (%s, answer v%s); update devagent on this "
                     "machine" % (version, answer and answer.get("v")),
        }[kind])
    v, reason = answer.get("v"), answer.get("reason")
    if v == 1 and answer.get("mode") != "ask":
        return silent("devagent %s at %s there is too old to answer; update devagent there"
                      % (version, path))
    def cap(key):
        return _cap(answer.get(key))

    detail = cap("detail")
    refused = {
        "not-configured": "project '%s' is not configured there" % cap("project"),
        "no-origin": "project '%s' has no origin issue source there" % cap("project"),
        "config": "its config is unusable (%s)" % detail,
        "state-unreadable": "devagent %s cannot read its state file %s (%s)"
                            % (version, cap("path"), detail),
        "bad-issue-id": "'%s' is not a usable issue id there (%s)" % (cap("issue"), detail),
    }
    if v == 1 and isinstance(reason, str) and reason in refused:
        return silent(refused[reason])
    places, checklist = answer.get("places"), answer.get("checklist")
    if (v != 1 or reason != "asked" or not isinstance(places, list)
            or not all(p in PLACES for p in places) or checklist not in CHECKLISTS):
        return silent("unexpected answer %s" % sanitize(str(reason))[:40])
    return ("has" if has_issue(places, checklist) else "not"), (places, checklist)


def _and(names):
    """"a", "a and b", "a, b and c"."""
    return names[0] if len(names) == 1 else ", ".join(names[:-1]) + " and " + names[-1]


def _machine_line(name, reading):
    kind, info = reading
    if kind == "silent":
        return "  %s: no answer (%s)" % (name, info)
    places, checklist = info
    shown = ", ".join(places)
    if kind == "has":
        return "  %s: has it (%s)" % (name, shown)
    if not places:
        if checklist == "finished":
            return "  %s: does not have it (its checklist is finished)" % name
        return "  %s: does not have it" % name
    why = "its checklist is finished" if checklist == "finished" else "it has no checklist"
    return "  %s: does not have it (named in %s, but %s)" % (name, shown, why)


def _machine_lines(machines):
    """One line per machine, as every where refusal ends."""
    return "".join(_machine_line(sanitize(m[0]), m[2]) + "\n" for m in machines)


def where(machines, project, n, issue_id, named):
    """#1155 D7: (code, stdout, stderr, index or None). <machines> is
    [(name, mode, reading)] in [hosts] order, this machine first; <named> is the
    host given, or None."""
    names = [sanitize(m[0]) for m in machines]
    holders = [i for i, m in enumerate(machines) if m[2][0] == "has"]
    silent = [i for i, m in enumerate(machines) if m[2][0] == "silent"]

    def refuse(line, code):
        return code, "", "launch: " + line + "\n" + _machine_lines(machines), None

    def places(i):
        return ", ".join(machines[i][2][1][0])

    def go(index, lines):
        for i in silent:
            if machines[i][1] == "none":
                lines.append("launch: note: %s was not asked (its [hosts] entry has no ssh)"
                             % names[i])
            else:
                lines.append("launch: warning: %s gave no answer (%s); %s may also be there"
                             % (names[i], machines[i][2][1], issue_id))
        return 0, "".join(l + "\n" for l in lines), "", index

    def many(found):
        who = [names[i] for i in found]
        both = " both" if len(who) == 2 else " all"
        one = "one of them" if len(who) == 2 else "all but one of them"
        return refuse("%s%s have %s, so nothing was started; remove the stale entries by hand "
                      "on %s (see \"A stale record\" in /devagent:launch). Do not run cleanup."
                      % (_and(who), both, issue_id, one), 7)

    if len(holders) >= 2:
        return many(holders)
    if named is not None:
        h = next(i for i, m in enumerate(machines) if m[0] == named)
        others = [i for i in holders if i != h]
        if others:
            o = others[0]
            return refuse("%s has %s (%s), so nothing was started on %s; launch it there: "
                          "/devagent:launch %s %s %s" % (names[o], issue_id, places(o),
                                                         names[h], project, n, names[o]), 7)
        if h in silent:
            return refuse("%s gave no answer (%s), so nothing was started"
                          % (names[h], machines[h][2][1]), 6)
        return go(h, [])
    if holders:
        o = holders[0]
        return go(o, ["launch: %s has %s (%s); launching there" % (names[o], issue_id, places(o))])
    if silent:
        return refuse("no machine that answered has %s, and %s gave no answer, so nothing was "
                      "started: %s may be there. Fix that, or name the machine: "
                      "/devagent:launch %s %s <host>"
                      % (issue_id, _and([names[i] for i in silent]), issue_id, project, n), 6)
    return refuse("no machine has %s, so nothing was started; name the machine to start it "
                  "on: /devagent:launch %s %s <host>, with <host> one of %s"
                  % (issue_id, project, n, ", ".join(names)), 7)


def header(root):
    """The locator's header line (hosts.sh) for this machine's own install at <root>."""
    try:
        with open(os.path.join(root, ".claude-plugin", "plugin.json"), encoding="utf-8") as fh:
            version = json.load(fh).get("version", "?")
    except Exception:
        version = "?"
    return HEADER + re.sub(r"[^A-Za-z0-9._+-]", "?", str(version)) + " " + root


# ---- the CLI ---------------------------------------------------------------------

def _read(path):
    try:
        with open(path, "rb") as fh:
            return fh.read()
    except OSError:
        return b""


# ---- #1156: the issue's platform in this machine's WBS.md ---------------------

@functools.lru_cache(maxsize=None)
def _wbs_parser():
    """wbs-parser.py, loaded on first use only (and once): the target imports
    this module for every ask, and never reads a WBS."""
    return _load("_launch_start_wbs_parser", "wbs-parser.py")


@functools.lru_cache(maxsize=None)
def _wbs_modules():
    """wbs-parser.py and wbs-tracker.py, loaded as _wbs_parser is."""
    return _wbs_parser(), _load("_launch_start_wbs_tracker", "wbs-tracker.py")


def _walk(node):
    """Every node under <node>, group rows included, in document order."""
    for child in node.get("children", []):
        yield child
        yield from _walk(child)


def wbs_platform(wbs, project, issue_id, sources):
    """#1156 D4/D5: what this machine's WBS.md says about <issue_id>'s platform.
    ("any",), ("need", <p>), ("warn", <text>) or ("refuse", <text>). <wbs> "-"
    means devdoc_dir is not set; <sources> are the origin source as
    wbs-tracker's config_sources reads it. Checks run in D5's order."""
    if wbs == "-":
        return ("warn", "devdoc_dir is not set for %s on this machine, so %s's platform is "
                        "not checked" % (project, issue_id))
    path = _cap(wbs)
    try:
        os.lstat(wbs)
    except (FileNotFoundError, NotADirectoryError):
        return ("warn", "no WBS.md at %s, so %s's platform is not checked" % (path, issue_id))
    except OSError as e:  # EACCES on a parent: unreadable, never missing
        return _wbs_unreadable(path, e, issue_id)
    wp, trk = _wbs_modules()

    def read():   # as wbs-parser's parse_file reads, its Windows retry included
        with open(wbs, encoding="utf-8", newline="") as fh:
            return fh.read()
    try:
        text = wp._retry_windows_share(read) if os.name == "nt" else read()
    except (OSError, UnicodeDecodeError) as e:
        return _wbs_unreadable(path, e, issue_id)
    with contextlib.redirect_stderr(io.StringIO()):  # an unclosed fence's notice
        tree = wp.parse_text(text, project=project)
        problems = wp.diagnose_text(text)["meta_problems"]
    unreadable = {}
    for line, code, message in problems:
        if code == wp.META_UNREADABLE:
            unreadable.setdefault(line, message)
    resolve = functools.lru_cache(maxsize=None)(lambda iid: trk.parse_leaf(sources, iid))
    rows = [n for n in _walk(tree)
            if trk.same_issue(sources, n["meta"].get("issue"), issue_id, resolve)]
    if not rows:
        tail = ""
        if unreadable:
            tail = " (lines %s have unreadable metadata)" % ", ".join(
                str(line) for line in sorted(unreadable))
        return ("warn", "no row of %s names %s, so its platform is not checked%s"
                % (path, issue_id, tail))
    values = []
    for n in rows:   # every row's own problem first, then any disagreement
        line = n["source_line"]
        value, warning = wp.platform_value(n["meta"])   # pure: safe before the check
        problem = unreadable.get(line, warning)
        if problem is not None:
            return ("refuse", "%s line %d: %s; nothing was started"
                    % (path, line, _cap(problem)))
        values.append(value)
    first = frozenset(values[0] or ())
    for n, value in zip(rows[1:], values[1:]):
        if frozenset(value or ()) != first:
            return ("refuse", "rows of %s that name %s disagree on platform (lines %d and %d), "
                              "so nothing was started; keep one row"
                    % (path, issue_id, rows[0]["source_line"], n["source_line"]))
    value = values[0]
    if value is None:
        return ("any",)
    if len(value) == 1:
        return ("need", value[0])
    return ("refuse", "%s needs a run on %s, so nothing was started; run it by hand"
            % (issue_id, _and(value)))


def platform_refusal(issue_id, need, name, os_value):
    """#1156 D5's after-ask rows: None when the chosen machine's `os` (its cleaned
    `uname -s`, None when its answer carries none) maps to <need>, else (code,
    text): 7 for another platform or a token outside the mapping, 6 for no `os`."""
    h = sanitize(name)
    if not isinstance(os_value, str):
        return (6, "%s needs %s; %s does not report its platform, so nothing was started; "
                   "update devagent there" % (issue_id, need, h))
    got = _wbs_parser().uname_platform(os_value)
    if got == need:
        return None
    if got is None:
        return (7, "%s needs %s; %s is not windows, linux or macos (uname -s: %s), so nothing "
                   "was started" % (issue_id, need, h, _cap(os_value) or "(unknown)"))
    return (7, "%s needs %s; %s is %s, so nothing was started" % (issue_id, need, h, got))


def _wbs_unreadable(path, e, issue_id):
    why = "not UTF-8" if isinstance(e, UnicodeDecodeError) else (
        getattr(e, "strerror", None) or type(e).__name__)
    return ("refuse", "cannot read %s (%s), so nothing was started; %s's platform cannot "
                      "be checked" % (path, _cap(why), issue_id))


def _print(answer):
    sys.stdout.write(json.dumps(answer, ensure_ascii=True) + "\n")


def _rc(text):
    if not re.fullmatch(r"[0-9]{1,3}", text):
        raise ValueError("bad rc: " + text)
    return int(text)


def main(argv):
    _hosts.utf8_streams()
    cmd = argv[0] if argv else ""
    if cmd == "render":
        # A bad render argv is a crash (1), never D7's 2.
        if (len(argv) != 8 or argv[2] not in ("local", "ssh")
                or not re.fullmatch(r"[0-9]{1,3}", argv[4])
                or not re.fullmatch(r"[0-9]{1,4}", argv[7])):
            print(USAGE, file=sys.stderr)
            return 1
        with open(argv[5], "rb") as fh:
            out = fh.read()
        with open(argv[6], "rb") as fh:
            err = fh.read()
        o, e, code = render(argv[1], argv[2], argv[3], int(argv[4]), out, err, int(argv[7]))
        sys.stdout.write(o)
        sys.stderr.write(e)
        return code
    if cmd == "where":
        # A bad where argv is a crash (1), as render's is.
        need = argv[7] if len(argv) == 8 else "-"
        if (len(argv) not in (7, 8) or not re.fullmatch(r"[1-9][0-9]{0,9}", argv[3])
                or not re.fullmatch(r"[0-9]{1,4}", argv[6])
                or (need != "-" and need not in _wbs_parser().PLATFORM_VALUES)):
            print(USAGE, file=sys.stderr)
            return 1
        d, project, n, issue_id, host, secs = argv[1:7]
        hosts, results = _table._load_dir(d)
        # No answer files (no ssh, or an unreadable .rc) reads as a crash, exit 1.
        machines = [(name, mode, ask_reading(mode, *(r or (1, b"", b"")), int(secs)))
                    for (name, mode, _dest), r in zip(hosts, results)]
        code, o, e, index = where(machines, project, n, issue_id,
                                  None if host == "-" else host)
        if code == 0:
            if need != "-":
                # #1156: the chosen machine's platform, from its own answer.
                name, mode, _dest = hosts[index]
                answer = _target_outcome(mode, *results[index])[3] if results[index] else None
                os_value = answer.get("os") if isinstance(answer, dict) else None
                refused = platform_refusal(issue_id, need, name, os_value)
                if refused is not None:
                    sys.stderr.write("launch: %s\n%s" % (refused[1], _machine_lines(machines)))
                    return refused[0]
            # Bytes, never text mode: a native Windows python would write CRLF.
            # Written before any line, so a failed write prints no go-ahead.
            with open(os.path.join(d, "where.idx"), "wb") as fh:
                fh.write(b"%d\n" % index)
        sys.stdout.write(o)
        sys.stderr.write(e)
        return code
    if cmd == "platform":
        # A bad platform argv is a crash (1), never its refusal's 2.
        if len(argv) != 4:
            print(USAGE, file=sys.stderr)
            return 1
        _wp, trk = _wbs_modules()
        got = wbs_platform(argv[1], argv[2], argv[3],
                           trk.config_sources(os.environ, "LAUNCH_WBS"))
        if got[0] == "refuse":
            sys.stderr.write("launch: %s\n" % got[1])
            return 2
        sys.stdout.write(" ".join(got) + "\n")
        return 0
    if cmd == "header" and len(argv) == 2:
        sys.stdout.write(header(argv[1]) + "\n")
        return 0
    if cmd == "sanitize" and len(argv) == 2:
        sys.stdout.write(sanitize(argv[1]) + "\n")
        return 0
    if cmd == "result" and len(argv) >= 2:
        keys = dict(a.split("=", 1) for a in argv[2:] if "=" in a)
        _print(result(argv[1], **keys))
        return 0
    if cmd == "ask" and len(argv) == 6:
        project, issue_id, state, glyph, os_token = argv[1:]
        _print(ask_answer(project, issue_id, state, None if glyph == "none" else glyph,
                          os_token))
        return 0
    if cmd == "decide" and len(argv) == 10:
        d, project, n, issue_id, state, glyph, agents_rc, src, wt = argv[1:]
        answer = decide(d, project, n, issue_id, state, None if glyph == "none" else glyph,
                        _rc(agents_rc), src, None if wt == "-" else wt)
        if answer is not None:
            _print(answer)
        return 0
    if cmd == "confirm" and len(argv) == 5 and argv[4] in ("more", "last"):
        d = argv[1]
        with open(os.path.join(d, "plan.json"), encoding="utf-8") as fh:
            plan = json.load(fh)
        before = records_of(_read(os.path.join(d, "agents.1.out"))) or []
        before_ids = {r["id"] for r in before if isinstance(r.get("id"), str)}
        records = records_of(_read(os.path.join(d, "poll.out"))) if _rc(argv[3]) == 0 else None
        answer = confirm_result(
            plan, before_ids, records, _rc(argv[2]),
            _read(os.path.join(d, "bg.out")).decode("utf-8", errors="replace"),
            _read(os.path.join(d, "bg.err")).decode("utf-8", errors="replace"),
            argv[4] == "last")
        if answer is not None:
            _print(answer)
        return 0
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SystemExit:
        raise
    except BaseException as e:  # a crash is exit 1, with one line
        print("launch_start.py: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        sys.exit(1)
