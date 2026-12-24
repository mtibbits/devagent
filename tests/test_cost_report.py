"""Tests for scripts/lib/cost-report.py (per-(project, issue), per-step token cost)."""
import contextlib
import gzip
import importlib.util
import io
import itertools
import json
import os
import re
import subprocess
import sys
import tracemalloc
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "lib" / "cost-report.py"

spec = importlib.util.spec_from_file_location("cost_report", SCRIPT)
cr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cr)

NP, NI = "(no project)", "(no issue)"


@pytest.fixture(autouse=True)
def _hermetic(tmp_path, monkeypatch):
    """No test reads the operator's config.toml or ~/.claude/projects (#730).

    The real config names a dozen projects; reading it would make known-project
    resolution green or red by accident. Subprocess tests inherit os.environ.
    """
    for sub in ("da-home", "claude", "cwd"):
        (tmp_path / sub).mkdir()
    monkeypatch.setenv("DA_HOME", str(tmp_path / "da-home"))
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "claude"))
    monkeypatch.chdir(tmp_path / "cwd")


def _usage(inp=0, read=0, w5=0, w1=0, out=0):
    return {
        "input_tokens": inp,
        "cache_read_input_tokens": read,
        "cache_creation_input_tokens": w5 + w1,
        "cache_creation": {"ephemeral_5m_input_tokens": w5, "ephemeral_1h_input_tokens": w1},
        "output_tokens": out,
    }


def _call(mid, usage, *tool_uses, stop_reason=None):
    """An assistant record; stop_reason defaults to "tool_use" when it carries a tool_use (#733)."""
    msg = {"id": mid, "usage": usage, "content": list(tool_uses)}
    if stop_reason is not None or tool_uses:
        msg["stop_reason"] = stop_reason or "tool_use"
    return {"type": "assistant", "message": msg}


def _tool(tid, name, **inp):
    return {"type": "tool_use", "id": tid, "name": name, "input": inp}


def _result(tid, text):
    return {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": tid, "content": text}]}}


def _typed(cmd, args):
    return {"type": "user", "message": {"content": f"<command-name>/devagent:{cmd}</command-name>\n<command-args>{args}</command-args>"}}


def _dispatch(tid, project, issue, n, step, mid):
    """A next.sh Bash call and its result carrying next.sh's header, byte for byte.

    The Bash call has no usage, so it is uncounted: it would be charged to the
    pair in force BEFORE the header (see test_dispatch_call_is_charged_to_the_prior_pair).
    """
    return [
        _call(mid, None, _tool(tid, "Bash", command='bash "x/scripts/next.sh" ' + project + " --auto")),
        _result(tid, f"dispatch: {project}/{issue} — step {n} ({step}), skill-backed"),
    ]


def _write(path, records, mtime=None, compact=False):
    """compact: Claude Code's own separators (no spaces), the shape real transcripts have."""
    path.parent.mkdir(parents=True, exist_ok=True)
    sep = (",", ":") if compact else None
    path.write_text("\n".join(json.dumps(r, separators=sep) for r in records) + "\n", encoding="utf-8")
    if mtime is not None:
        os.utime(path, (mtime, mtime))


def _subagent(session_path, name, tool_use_id, records):
    sub = session_path.with_suffix("") / "subagents" / f"{name}.jsonl"
    _write(sub, records)
    sub.with_suffix(".meta.json").write_text(json.dumps({"toolUseId": tool_use_id}), encoding="utf-8")


def _config(names):
    """Write DA_HOME/config.toml naming each project in its own [project.<name>] table."""
    _config_dirs({n: {"source_dir": f"/x/{n}"} for n in names})


def _cwd_slug():
    """The cwd's transcript-dir name, built here for fixtures rather than taken from default_dirs under test."""
    return re.sub(r"[^A-Za-z0-9]", "-", os.getcwd())


def _cli(*args, cwd=None):
    return subprocess.run(
        [sys.executable, str(SCRIPT), *map(str, args)],
        capture_output=True, encoding="utf-8", cwd=cwd,
    )


def _calls(rows, key):
    return sum(r.calls for r in rows[key].values())


def _per_issue(rows):
    """{issue: (calls, main, sub)}, summed over projects."""
    out = {}
    for (_, issue), steps in rows.items():
        c, m, s = out.get(issue, (0, 0.0, 0.0))
        out[issue] = (
            c + sum(r.calls for r in steps.values()),
            m + sum(r.main for r in steps.values()),
            s + sum(r.sub for r in steps.values()),
        )
    return out


def _session(tmp_path):
    """One session: pull 42, draft (launches a subagent), a stray Read of a dispatch line, implement."""
    d = tmp_path / "proj"
    _write(d / "s1.jsonl", [
        _typed("pull", "devagent origin 42"),
        _call("m1", _usage(inp=10)),
        _call("m2", _usage(out=1), _tool("b1", "Bash", command='bash "x/scripts/next.sh" devagent --auto')),
        _result("b1", "dispatch: devagent/Issue-42 — step 2 (draft), skill-backed\n→ Run /devagent:draft devagent Issue-42"),
        _call("m3", _usage(read=1000), _tool("a1", "Agent", description="planner")),
        _call("m3", _usage(read=1000)),  # a second content block of the same message: counted once
        _call("m4", _usage(out=1), _tool("r1", "Read", file_path="some/test.bats")),
        _result("r1", "dispatch: devagent/Issue-99 — step 9 (implement), skill-backed"),  # not next.sh: ignored
        _call("m5", _usage(w1=100)),
        _call("m6", _usage(out=1), _tool("b2", "Bash", command='bash "x/scripts/next.sh" devagent --auto --chained')),
        _result("b2", "dispatch: devagent/Issue-42 — step 9 (implement), skill-backed"),
        _call("m7", _usage(w5=100, read=5000)),
    ])
    _subagent(d / "s1.jsonl", "agent-x", "a1", [_call("s1", _usage(out=10)), _call("s2", _usage(read=100))])
    return d


# --- Task 1: migrated tests (keys and expected lines changed only) ----------

def test_call_cost_weights_each_token_class():
    assert cr.call_cost(_usage(inp=1, read=10, w5=4, w1=2, out=1)) == 1 + 1 + 5 + 4 + 5


def test_call_cost_without_a_write_split_prices_writes_as_5m():
    u = {"cache_creation_input_tokens": 4}
    assert cr.call_cost(u) == 5


def test_steps_follow_next_dispatches_and_typed_commands(tmp_path):
    rows, sessions = cr.collect([_session(tmp_path)], None)
    steps = rows[("devagent", "Issue-42")]
    assert list(steps) == ["pull", "draft", "implement"]
    # A call belongs to the step that made it: m2 runs next.sh during pull.
    assert steps["pull"].main == 10 + 5              # m1, m2
    assert steps["draft"].calls == 4                 # m3 once, m4, m5, m6: the Read did not move the step
    assert steps["draft"].main == 100 + 5 + 200 + 5
    assert steps["implement"].main == 125 + 500      # m7
    assert steps["implement"].peak == 5100
    assert not any(k[1] == "Issue-99" for k in rows)
    assert sessions[("devagent", "Issue-42")] == {"s1"}


def test_subagent_is_charged_to_the_step_that_launched_it(tmp_path):
    rows, _ = cr.collect([_session(tmp_path)], None)
    assert rows[("devagent", "Issue-42")]["draft"].sub == 50 + 10
    assert sum(r.sub for r in rows[("devagent", "Issue-42")].values()) == 60


def test_issue_filter_skips_other_sessions(tmp_path):
    d = _session(tmp_path)
    _write(d / "s2.jsonl", [_typed("pull", "devagent origin 7"), _call("n1", _usage(inp=3))])
    rows, _ = cr.collect([d], "Issue-7")
    assert list(rows) == [("devagent", "Issue-7")]
    rows, _ = cr.collect([d], "Issue-42")
    assert list(rows) == [("devagent", "Issue-42")]


def test_summary_line_is_one_pasteable_line(tmp_path):
    rows, sessions = cr.collect([_session(tmp_path)], "Issue-42")
    line = cr.report(rows, sessions, str(tmp_path), summary=True)
    assert "\n" not in line
    assert line.startswith("devagent/Issue-42: 0.0M input-token equivalents over 1 session(s), 7 calls, peak context 5K")


def test_cli_accepts_a_bare_issue_number(tmp_path):
    run = _cli("--transcripts", _session(tmp_path), "--issue", "42")
    assert run.returncode == 0, run.stderr
    assert "devagent/Issue-42:" in run.stdout
    assert "implement" in run.stdout


def test_cli_reports_an_issue_with_no_calls(tmp_path):
    run = _cli("--transcripts", _session(tmp_path), "--issue", "5")
    assert run.returncode == 1
    assert "no calls attributed to Issue-5" in run.stderr


# --- Task 1: single-project equivalence guard (AC9) -------------------------

def _single_project_fixture(tmp_path):
    """One project, two sessions, every rule that preserves per-issue totals."""
    d = tmp_path / "single"
    s1 = d / "s1.jsonl"
    _write(s1, [
        _call("m0", _usage(inp=7)),                                   # before any signal
        _typed("pull", "devagent origin 42"),
        _call("m1", _usage(inp=10)),
        *_dispatch("b1", "devagent", "Issue-42", 2, "draft", "d1"),
        _call("m2", _usage(read=1000), _tool("a1", "Agent", description="planner")),
        _call("m2", _usage(read=1000)),                               # duplicated message id: counted once
        _call("m3", _usage(out=2), _tool("k1", "Skill", skill="devagent:quality")),
        _typed("draft", "Issue-42"),                                  # exception, keep branch
        _call("m4", _usage(w5=40)),
        *_dispatch("b2", "devagent", "Issue-42", 9, "implement", "d2"),
        _call("m5", _usage(inp=3)),
        _typed("draft", "Issue-43"),                                  # exception, reset branch
        _call("m6", _usage(inp=11)),
        _typed("catchup", "devagent"),                                # project only
        _call("m7", _usage(inp=13)),
    ], mtime=1_000_000)
    _subagent(s1, "agent-a", "a1", [_call("sa1", _usage(out=10)), _call("sa2", _usage(read=100))])
    _write(d / "s2.jsonl", [
        _call("n0", _usage(inp=5)),
        *_dispatch("b3", "devagent", "Issue-43", 9, "implement", "d3"),
        _call("n1", _usage(inp=17)),
        _call("n1", _usage(inp=17)),
    ], mtime=2_000_000)
    return d


# Captured from the unchanged module (846c19c's cost-report.py) by
# analysis/2026-11-07-t1-baseline-totals-run.txt; never from new code.
BASELINE_TOTALS = {
    "(no issue)": (2, 12.0, 0.0),
    "Issue-42": (5, 173.0, 60.0),
    "Issue-43": (3, 41.0, 0.0),
}


def test_single_project_totals_match_846c19c(tmp_path):
    rows, _ = cr.collect([_single_project_fixture(tmp_path)], None)
    assert _per_issue(rows) == BASELINE_TOTALS


# --- Task 2: attribution (collect level) ------------------------------------

def _ac1_fixture(tmp_path):
    """Session A dispatches alpha/Issue-4; session B pulls beta 4 and launches one subagent."""
    d = tmp_path / "ac1"
    _alpha_session(d)
    b = d / "B.jsonl"
    _write(b, [
        _typed("pull", "beta origin 4"),
        _call("bm1", _usage(inp=50), _tool("a1", "Agent", description="planner")),
    ], mtime=2_000_000)
    _subagent(b, "agent-1", "a1", [_call("s1", _usage(out=100_000))])
    return d


def test_same_number_in_two_projects_is_kept_apart(tmp_path):
    rows, sessions = cr.collect([_ac1_fixture(tmp_path)], None)
    alpha, beta = ("alpha", "Issue-4"), ("beta", "Issue-4")
    assert set(rows) == {alpha, beta}
    assert _calls(rows, alpha) == 1
    assert sum(r.main for r in rows[alpha].values()) == 100
    assert sum(r.sub for r in rows[beta].values()) == 500_000
    assert sessions[alpha] == {"A"}
    assert sessions[beta] == {"B"}


def _one(tmp_path, records, name="s"):
    d = tmp_path / name
    _write(d / "s.jsonl", records)
    return d


def test_project_only_command_keeps_the_pair(tmp_path):
    _config(["weave"])
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "revision", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed("catchup", "weave"),
        _call("c2", _usage(inp=1)),
    ])], None)
    assert set(rows) == {("revision", "Issue-4")}
    assert _calls(rows, ("revision", "Issue-4")) == 2


def test_switch_sets_project_and_issue_together(tmp_path):
    _config(["alpha", "beta"])
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed("switch", "beta Issue-8"),
        _call("c2", _usage(inp=1)),
    ])], None)
    assert _calls(rows, ("beta", "Issue-8")) == 1
    assert _calls(rows, ("alpha", "Issue-4")) == 1
    # A dispatch is atomic too: it replaces a typed pair's project and issue together.
    rows, _ = cr.collect([_one(tmp_path, [
        _typed("impact", "alpha Issue-4"),
        _call("c3", _usage(inp=1)),
        *_dispatch("b2", "beta", "Issue-4", 9, "implement", "d2"),
        _call("c4", _usage(inp=1)),
    ], name="s2")], None)
    assert _calls(rows, ("alpha", "Issue-4")) == 1
    assert _calls(rows, ("beta", "Issue-4")) == 1


def test_fresh_session_typed_project_and_issue(tmp_path):
    _config(["alpha"])
    rows, _ = cr.collect([_one(tmp_path, [_typed("impact", "alpha Issue-4"), _call("c1", _usage(inp=1))])], None)
    assert set(rows) == {("alpha", "Issue-4")}


def test_typed_issue_without_project_is_unattributed(tmp_path):
    rows, _ = cr.collect([_one(tmp_path, [_typed("draft", "Issue-4"), _call("c1", _usage(inp=1))])], None)
    assert set(rows) == {(NP, "Issue-4")}


def test_typed_issue_without_project_keeps_pair_only_for_the_same_issue(tmp_path):
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed("draft", "Issue-4"),
        _call("c2", _usage(inp=1)),
    ])], None)
    assert set(rows) == {("alpha", "Issue-4")}
    assert _calls(rows, ("alpha", "Issue-4")) == 2
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed("draft", "Issue-9"),
        _call("c2", _usage(inp=1)),
    ], name="s2")], None)
    assert _calls(rows, (NP, "Issue-9")) == 1
    assert ("alpha", "Issue-9") not in rows


def test_free_text_first_argument_is_not_a_project(tmp_path):
    rows, _ = cr.collect([_one(tmp_path, [_typed("draft", "fix Issue-4"), _call("c1", _usage(inp=1))])], None)
    assert set(rows) == {(NP, "Issue-4")}
    assert not any(k[0] == "fix" for k in rows)


def test_history_project_flag_moves_the_pair(tmp_path):
    _config(["alpha", "beta"])
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed("history", "--project beta Issue-8"),
        _call("c2", _usage(inp=1)),
    ])], None)
    assert _calls(rows, ("beta", "Issue-8")) == 1
    assert _calls(rows, ("alpha", "Issue-4")) == 1


def test_known_projects_come_from_config_or_dispatch_headers(tmp_path, capsys):
    impact = [_typed("impact", "alpha Issue-4"), _call("c1", _usage(inp=1))]
    # Leg 1: config names alpha.
    _config(["alpha"])
    rows, _ = cr.collect([_one(tmp_path, impact, name="leg1")], None)
    assert set(rows) == {("alpha", "Issue-4")}
    # Leg 2: no config file: alpha is free text, and nothing errors.
    Path(os.environ["DA_HOME"], "config.toml").unlink()
    rows, _ = cr.collect([_one(tmp_path, impact, name="leg2")], None)
    assert set(rows) == {(NP, "Issue-4")}
    assert capsys.readouterr().err == ""
    # Leg 3: no config, but a LATER session's dispatch header names alpha.
    d = tmp_path / "leg3"
    _write(d / "impact.jsonl", impact, mtime=1_000_000)
    _write(d / "later.jsonl", [
        *_dispatch("b1", "alpha", "Issue-1", 9, "implement", "d1"),
        _call("c2", _usage(inp=1)),
    ], mtime=2_000_000)
    rows, _ = cr.collect([d], None)
    assert _calls(rows, ("alpha", "Issue-4")) == 1
    assert (NP, "Issue-4") not in rows
    # Leg 4: a malformed config warns once and falls back to dispatch headers.
    Path(os.environ["DA_HOME"], "config.toml").write_text("[project.alpha\n", encoding="utf-8")
    capsys.readouterr()
    rows, _ = cr.collect([d], None)
    assert _calls(rows, ("alpha", "Issue-4")) == 1
    err = capsys.readouterr().err
    assert err.startswith("cost-report: cannot read ") and err.count("\n") == 1


def test_unreadable_transcript_is_skipped_not_fatal(tmp_path):
    """A *.jsonl that cannot be opened (here a directory) is skipped with a warning; the rest still report."""
    root = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects"
    _write(root / "X" / "A.jsonl", [*_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"), _call("c1", _usage(inp=1))])
    (root / "Y" / "broken.jsonl").mkdir(parents=True)
    _write(root / "Y" / "B.jsonl", [_call("c2", _usage(inp=1))])
    (root / "Y" / "B" / "subagents" / "agent-bad.jsonl").mkdir(parents=True)   # #731: subagents are agent-*
    run = _cli("--project", "alpha", "--issue", "Issue-4", "--summary")
    assert run.returncode == 0, run.stderr
    assert _lines(run.stdout)[0].startswith("alpha/Issue-4: ")
    skipped = _skipped_lines(run.stderr)
    # agent-bad has no .meta.json: charged to (no project)/(no issue), unprinted, so never opened (#1084).
    assert len(skipped) == 1 and "broken.jsonl" in skipped[0]
    every = _cli("--all-dirs", "--summary")
    assert len(_skipped_lines(every.stderr)) == 2


def test_malformed_usage_or_input_is_skipped_not_fatal(tmp_path):
    """A non-object usage or tool input is skipped like any bad record; the calls around it still count."""
    bad_usage = _call("z1", _usage(inp=1))
    bad_usage["message"]["usage"] = "oops"
    bad_input = _call("z2", _usage(inp=1), {"type": "tool_use", "id": "t9", "name": "Bash", "input": ["x"]})
    bad_input["message"]["usage"] = ["oops"]
    d = _one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)), bad_usage, bad_input, _call("c2", _usage(inp=1)),
    ])
    _subagent(d / "s.jsonl", "agent-x", "nobody", [bad_usage, _call("s1", _usage(inp=1))])
    rows, _ = cr.collect([d], None)
    assert _calls(rows, ("alpha", "Issue-4")) == 2
    assert rows[(NP, NI)][cr.NO_STEP].sub == 1.0


def test_known_project_shaped_like_an_issue_never_doubles_as_the_issue(tmp_path):
    _config(["alpha", "beta", "ml-2"])
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed("impact", "ml-2 --project beta"),
        _call("c2", _usage(inp=1)),
    ])], None)
    assert set(rows) == {("alpha", "Issue-4")}


@pytest.mark.parametrize("args,message", [
    ((), "cost-report: no transcript dir; pass --transcripts ~/.claude/projects/<slug>"),
    (("--all-dirs",), "cost-report: no transcript dir under {root}"),
])
def test_cli_no_transcript_dir_messages(tmp_path, args, message):
    root = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects"
    run = _cli(*args)
    assert run.returncode == 2
    assert run.stderr.strip() == message.format(root=root)


def test_pull_without_origin_or_fork_sets_nothing(tmp_path):
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed("pull", "7"),
        _call("c2", _usage(inp=1)),
    ])], None)
    assert _calls(rows, ("alpha", "Issue-4")) == 2
    assert not any(k[1] == "Issue-7" for k in rows)


def test_project_match_is_exact_and_case_sensitive(tmp_path):
    _config(["revision"])
    rows, _ = cr.collect([_one(tmp_path, [_typed("impact", "reVision Issue-4"), _call("c1", _usage(inp=1))])], None)
    assert set(rows) == {(NP, "Issue-4")}


def test_calls_before_any_pair_are_no_project_no_issue(tmp_path):
    rows, _ = cr.collect([_one(tmp_path, [_call("c1", _usage(inp=1))])], None)
    assert set(rows) == {(NP, NI)}


def test_dispatch_call_is_charged_to_the_prior_pair(tmp_path):
    """Inverse guard: green at 846c19c on the issue part (preserved semantics)."""
    rows, _ = cr.collect([_one(tmp_path, [
        _call("m1", _usage(inp=1), _tool("b1", "Bash", command='bash "x/scripts/next.sh" alpha --auto')),
        _result("b1", "dispatch: alpha/Issue-4 — step 9 (implement), skill-backed"),
        _call("m2", _usage(inp=2)),
    ])], None)
    assert _per_issue(rows) == {NI: (1, 1.0, 0.0), "Issue-4": (1, 2.0, 0.0)}
    assert set(rows) == {(NP, NI), ("alpha", "Issue-4")}


def test_pull_with_trailing_argument_attributes_like_pull_sh(tmp_path):
    # #1099: pull.sh's positional form always ignored what follows the number (it
    # read only $1..$3), so this pull succeeded; cost-report now charges it too.
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed("pull", "beta origin 7 extra"),
        _call("c2", _usage(inp=1)),
    ])], None)
    assert _calls(rows, ("alpha", "Issue-4")) == 1
    assert _calls(rows, ("beta", "Issue-7")) == 1


def test_unreadable_records_are_skipped(tmp_path):
    d = tmp_path / "s"
    d.mkdir()
    lines = [
        json.dumps(_call("c1", _usage(inp=1))),
        '["usage"]',                                  # valid JSON, not a dict
        '"tool_use"',                                 # valid JSON, not a dict
        "null",
        "[" * 100_000 + '"usage"',                    # deeper than the recursion limit
        json.dumps(_call("c2", _usage(inp=1))),
    ]
    (d / "s.jsonl").write_text("\n".join(lines) + "\n", encoding="utf-8")
    rows, _ = cr.collect([d], None)
    assert _calls(rows, (NP, NI)) == 2


# Each case starts from dispatch alpha/Issue-4 (config: alpha, beta) and names the
# pair the call AFTER the typed command must be charged to. One must-trip and one
# must-not-trip case per shape found in the laptop-dad census (Task 4b).
REAL_SHAPES = [
    ("pull", "beta origin 7", ("beta", "Issue-7")),
    ("pull", "beta 7", ("beta", "Issue-7")),               # #1099: the tokenless form pulls; #730's no-op reversed
    ("pull", "beta fork 7", ("beta", "Issue-Fork-7")),
    ("pull", "beta upstream 7", ("alpha", "Issue-4")),
    ("resume", "beta Issue-8", ("beta", "Issue-8")),
    ("resume", "gamma Issue-8", (NP, "Issue-8")),
    ("resume", "Issue-9", (NP, "Issue-9")),
    ("resume", "Issue-4", ("alpha", "Issue-4")),
    ("revise", "beta Issue-8", ("beta", "Issue-8")),
    ("revise", "Issue-4", ("alpha", "Issue-4")),
    ("next", "beta --auto", ("alpha", "Issue-4")),
    ("next", "beta Issue-8 --auto", ("alpha", "Issue-4")),
    ("unstuck", "beta", ("alpha", "Issue-4")),
    ("unstuck", "beta Issue-8", ("beta", "Issue-8")),
    # Added from the 2026-11-07 laptop-dad census (analysis/2026-11-07-t4b-transcript-shape-run.txt).
    ("pull", "gamma origin 7", ("gamma", "Issue-7")),      # a pull's project need not be known
    ("pull", "beta", ("alpha", "Issue-4")),
    ("next", "beta origin 7", ("alpha", "Issue-4")),
    ("next", "beta 7 --auto", ("alpha", "Issue-4")),
    ("where", "beta", ("alpha", "Issue-4")),
    ("sync", "beta", ("alpha", "Issue-4")),
    ("park", "beta Issue-8", ("beta", "Issue-8")),
    ("park", "beta 8", ("beta", "Issue-8")),              # a bare number in the grammar's issue slot (#1053)
    ("resume", "beta 8", ("beta", "Issue-8")),
    ("unstuck", "beta 8", ("alpha", "Issue-4")),
    ("updatewbs", "beta Issue-8", ("beta", "Issue-8")),
    ("updatewbs", "beta 8", ("beta", "Issue-8")),         # step 21 takes the issue it is handed (#884)
    ("wbs", "update beta", ("alpha", "Issue-4")),         # a known project only as a later argument
    ("ship", "", ("alpha", "Issue-4")),
    # Fork ids (#891); only the two standard prefixes are read, as before.
    ("resume", "beta Issue-Fork-8", ("beta", "Issue-Fork-8")),
    ("resume", "beta ABC-Fork-12", ("alpha", "Issue-4")),
    ("resume", "beta Issue-Fork-", ("alpha", "Issue-4")),
    ("resume", "beta Issue-PROJ-12", ("alpha", "Issue-4")),
]


@pytest.mark.parametrize("cmd,args,expected", REAL_SHAPES, ids=[f"{c} {a}" for c, a, _ in REAL_SHAPES])
def test_real_typed_shapes(tmp_path, cmd, args, expected):
    _config(["alpha", "beta"])
    prior = ("alpha", "Issue-4")
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed(cmd, args),
        _call("c2", _usage(inp=1)),
    ])], None)
    if expected == prior:
        assert set(rows) == {prior}
        assert _calls(rows, prior) == 2
    else:
        assert set(rows) == {prior, expected}
        assert _calls(rows, prior) == 1
        assert _calls(rows, expected) == 1


# --- Issue-891: fork-tracker issues -----------------------------------------

def test_typed_fork_id_moves_the_pair(tmp_path):
    _config(["alpha"])
    rows, _ = cr.collect([_one(tmp_path, [
        _typed("pull", "alpha origin 7"),
        _call("c1", _usage(inp=1)),
        _typed("switch", "alpha Issue-Fork-132"),
        _call("c2", _usage(inp=1)),
    ])], None)
    assert {k: _calls(rows, k) for k in rows} == {("alpha", "Issue-7"): 1, ("alpha", "Issue-Fork-132"): 1}


def test_typed_fork_id_as_last_path_segment(tmp_path):
    _config(["alpha"])
    rows, _ = cr.collect([_one(tmp_path, [
        _typed("catchup", "c:/devdoc/alpha/Issue-Fork-132/"),
        _call("c1", _usage(inp=1)),
    ])], None)
    assert set(rows) == {(NP, "Issue-Fork-132")}


@pytest.mark.parametrize("args", ["alpha fork 132", "alpha 132 --fork"])
def test_cli_fork_pull_reports_under_fork_id(tmp_path, args):
    d = tmp_path / "t"
    _write(d / "s.jsonl", [_typed("pull", args), _call("c1", _usage(inp=1))])
    r = _cli("--transcripts", d, "--issue", "Issue-Fork-132", "--summary")
    assert r.returncode == 0, r.stderr
    assert r.stdout.startswith("alpha/Issue-Fork-132: ")
    assert " 1 calls," in r.stdout
    r = _cli("--transcripts", d, "--issue", "Issue-132")
    assert r.returncode == 1
    assert "no calls attributed to Issue-132" in r.stderr


def test_dispatched_fork_id_is_unchanged(tmp_path):
    _config(["alpha"])
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-Fork-132", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
    ])], None)
    assert set(rows) == {("alpha", "Issue-Fork-132")}


PULL_CMD = 'bash "x/scripts/pull.sh" alpha 42; echo "exit=$?"'
PULL_OUT = "pull.sh: pulled o/r#42 into /d\npulled Issue-Fork-42"


def _pull_run(tid, mid, cmd=PULL_CMD, text=PULL_OUT, **extra):
    """A counted call that runs cmd in Bash, and its result; extra goes on the result record."""
    return [_call(mid, _usage(inp=1), _tool(tid, "Bash", command=cmd)), {**_result(tid, text), **extra}]


def _keyed(tmp_path, *records, compact=False):
    """{pair: calls} of one session holding records."""
    _config(["alpha", "beta"])
    d = tmp_path / "s"
    _write(d / "s.jsonl", records, compact=compact)
    rows, _ = cr.collect([d], None)
    return {k: _calls(rows, k) for k in rows}


def test_flagless_pull_keys_from_the_pulled_line(tmp_path):
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), *_pull_run("b1", "c1"), _call("c2", _usage(inp=1)), compact=True)
    assert got == {("alpha", "Issue-Fork-42"): 2}


def test_pulled_line_overrides_the_typed_flag(tmp_path):
    got = _keyed(tmp_path, _typed("pull", "alpha 42 --origin"), *_pull_run("b1", "c1"), _call("c2", _usage(inp=1)))
    assert got == {("alpha", "Issue-Fork-42"): 2}


def test_pulled_line_accepts_crlf(tmp_path):
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), *_pull_run("b1", "c1", text="pulled Issue-Fork-42\r\nexit=0\r\n"))
    assert got == {("alpha", "Issue-Fork-42"): 1}


@pytest.mark.parametrize("extra,issue", [
    ({"toolUseResult": {"stdout": "pulled Issue-Fork-42\n", "stderr": ""}}, "Issue-Fork-42"),
    ({"toolUseResult": "pulled Issue-Fork-42"}, "Issue-42"),
    ({"toolUseResult": {"stderr": "x"}, "note": "pulled Issue-Fork-42"}, "Issue-42"),
    ({"toolUseResult": {"stdout": None}, "note": "pulled Issue-Fork-42"}, "Issue-42"),
])
def test_pulled_line_from_a_repl_record(tmp_path, extra, issue):
    """A Bash call made through the REPL tool has an empty content; its output is in toolUseResult.stdout."""
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), *_pull_run("repl_1", "c1", text="", **extra), _call("c2", _usage(inp=1)))
    assert got == {("alpha", issue): 2}


def test_pulled_line_from_a_retry(tmp_path):
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), *_pull_run("b1", "c1", text="pull.sh: gh failed"),
                 *_pull_run("b2", "c2"), _call("c3", _usage(inp=1)))
    assert got == {("alpha", "Issue-Fork-42"): 3}


def test_pulled_pair_survives_a_typed_command(tmp_path):
    use, result = _pull_run("b1", "c1")
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), use, _typed("draft", "alpha 42"), _call("c2", _usage(inp=1)),
                 result, _call("c3", _usage(inp=1)))
    assert got == {("alpha", "Issue-Fork-42"): 3}


def test_pulled_pair_ends_at_another_dispatch(tmp_path):
    use, result = _pull_run("b1", "c1")
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), use, *_dispatch("n1", "alpha", "Issue-Fork-9", 2, "draft", "d1"),
                 _call("c2", _usage(inp=1)), result, _call("c3", _usage(inp=1)))
    assert got == {("alpha", "Issue-Fork-42"): 1, ("alpha", "Issue-Fork-9"): 2}


def test_pulled_line_rekeys_subagent_and_time(tmp_path):
    _config(["alpha"])
    use, result = _pull_run("b1", "c1")
    d = tmp_path / "s"
    _write(d / "s.jsonl", _ts([(_typed("pull", "alpha 42"), 0), (_agent("c0", "a1", inp=1), 1), (use, 2), (result, 3),
                               (_call("c2", _usage(inp=1)), 4)]))
    _subagent(d / "s.jsonl", "agent-x", "a1", _ts([(_call("sm1", _usage(inp=100)), 1), (_call("sm2", _usage(inp=100)), 2)]))
    times = {}
    rows, _ = cr.collect([d], None, timing=cr.TimeRules(), times=times)
    fork = ("alpha", "Issue-Fork-42")
    assert set(rows) == {fork}
    assert sum(r.sub for r in rows[fork].values()) == 200
    assert times[fork].busy > 0 and ("alpha", "Issue-42") not in times


@pytest.mark.parametrize("cmd,text", [
    ("cat x/scripts/pull.sh", PULL_OUT),
    ('grep "pull.sh alpha" log', PULL_OUT),
    ("echo pull.sh alpha 42", PULL_OUT),
    ("tail -5 log", PULL_OUT),
    ("bash x/scripts/pull.sh beta 42", PULL_OUT),
    (PULL_CMD, "pulled Issue-Fork-43"),
    (PULL_CMD, "pulled Issue-Fork-142"),
    (PULL_CMD, "pulled Issue-42\npulled Issue-Fork-42"),
    (PULL_CMD, "  pulled Issue-Fork-42"),
    (PULL_CMD, "pulled Issue-Fork-42 ok"),
    (PULL_CMD, "pull.sh: gh failed"),
])
def test_untrusted_pulled_line_is_ignored(tmp_path, cmd, text):
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), *_pull_run("b1", "c1", cmd, text), _call("c2", _usage(inp=1)))
    assert got == {("alpha", "Issue-42"): 2}


def test_pull_run_without_a_typed_pull_moves_nothing(tmp_path):
    got = _keyed(tmp_path, *_dispatch("n1", "alpha", "Issue-4", 9, "implement", "d1"), *_pull_run("b1", "c1"),
                 _call("c2", _usage(inp=1)))
    assert got == {("alpha", "Issue-4"): 2}


def test_first_pulled_line_wins(tmp_path):
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), *_pull_run("b1", "c1"),
                 *_pull_run("b2", "c2", text="pulled Issue-42"), _call("c3", _usage(inp=1)))
    assert got == {("alpha", "Issue-Fork-42"): 3}


def test_same_number_dispatch_settles_the_pending_pull(tmp_path):
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), _call("c1", _usage(inp=1)),
                 *_dispatch("n1", "alpha", "Issue-42", 2, "draft", "d1"), _call("c2", _usage(inp=1)), *_pull_run("b1", "c3"))
    assert got == {("alpha", "Issue-42"): 3}


def test_later_typed_pull_replaces_the_pending_one(tmp_path):
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), _call("c1", _usage(inp=1)), _typed("pull", "alpha 43"),
                 *_pull_run("b1", "c2", "bash x/pull.sh alpha 43", "pulled Issue-Fork-43"), _call("c3", _usage(inp=1)))
    assert got == {("alpha", "Issue-42"): 1, ("alpha", "Issue-Fork-43"): 2}


def test_retyped_pull_keys_every_attempt(tmp_path):
    """The same pull typed again after a failure: the line keys both attempts, not the issue worked on in between."""
    got = _keyed(tmp_path, _typed("pull", "alpha 42"), *_pull_run("b1", "c1", text="pull.sh: gh failed"),
                 _typed("switch", "alpha 7"), _call("c2", _usage(inp=1)),
                 _typed("pull", "alpha 42"), *_pull_run("b2", "c3"), _call("c4", _usage(inp=1)))
    assert got == {("alpha", "Issue-Fork-42"): 3, ("alpha", "Issue-7"): 1}


def test_retyped_pull_with_another_flag_is_another_pull(tmp_path):
    got = _keyed(tmp_path, _typed("pull", "alpha 42 --origin"), _call("c1", _usage(inp=1)),
                 _typed("pull", "alpha 42"), *_pull_run("b1", "c2"))
    assert got == {("alpha", "Issue-42"): 1, ("alpha", "Issue-Fork-42"): 1}


@pytest.mark.parametrize("cmd,projects", [
    ('bash "${CLAUDE_PLUGIN_ROOT}/scripts/pull.sh" alpha 42', {"alpha"}),
    ('"x/scripts/pull.sh" "alpha" 42', {"alpha"}),
    ("bash x/pull.sh alpha 42 2>&1; echo $?", {"alpha"}),
    ('bash "x/pull.sh" \\\n  alpha 42', {"alpha"}),
    ("out=$(bash x/pull.sh alpha 42)", {"alpha"}),
    ("cd /y && bash x/pull.sh alpha 42 | tail -3", {"alpha"}),
    ('bash -c "x/pull.sh alpha 42"', {"alpha"}),
    ("bash -c 'out=$(x/pull.sh alpha 42); echo $out'", {"alpha"}),
    ('grep "pull.sh alpha" f', set()),
    ("echo pull.sh alpha 42", set()),
    ("cat x/pull.sh", set()),
    ("bats tests/pull.bats", set()),
    ("bash -x x/pull.sh alpha 42", set()),      # accepted miss: the typed key stands
])
def test_pull_command_shapes(cmd, projects):
    assert cr._pull_projects(cmd) == projects


# --- Issue-1053: bare issue numbers and --project= ---------------------------

KNOWN_1053 = {"devagent", "gantry"}
PRIOR_1053 = ("p0", "Issue-1")


def _pair_after(name, args):
    """The pair after a typed command, from the current pair (p0, Issue-1)."""
    args = tuple(args.split()) if isinstance(args, str) else args
    return cr._typed_pair(name, args, PRIOR_1053, "s0", KNOWN_1053)[0]


@pytest.mark.parametrize("name,args,expected", [
    ("resume", "devagent 700", ("devagent", "Issue-700")),
    ("switch", "devagent 700", ("devagent", "Issue-700")),
    ("resume", "devagent 249 --fork", ("devagent", "Issue-Fork-249")),
    ("draft", "devagent 42 fix --fork", ("devagent", "Issue-42")),     # a flag not right after the number is note text
    ("history", "--project devagent 700", ("devagent", "Issue-700")),
    ("history", "--project=devagent 700", ("devagent", "Issue-700")),
    ("history", "700 --project devagent", ("devagent", "Issue-700")),
    ("history", "700 --project=devagent", ("devagent", "Issue-700")),  # its grammar has the option
    ("draft", "devagent 42 like Issue-40", ("devagent", "Issue-42")),  # the slot beats a later token
    ("draft", "devagent 1053 read --project=NAME", ("devagent", "Issue-1053")),
    ("park", "devagent 8 --reason waiting on --project=x", ("devagent", "Issue-8")),
    ("draft", "devagent Issue-42 support --project=gantry", ("devagent", "Issue-42")),
    ("draft", "42 support --project=gantry", (NP, "Issue-42")),        # note text after a leading issue too
    ("draft", "Issue-42 support --project=gantry", (NP, "Issue-42")),
    ("draft", "Issue-42 support --project=foo-2", (NP, "Issue-42")),
    ("resume", "zz 700", (NP, "Issue-700")),
    ("draft", "700", (NP, "Issue-700")),
    # Must not trip: no issue slot there, note text, or a command outside the table.
    ("resume", "700", PRIOR_1053),
    ("draft", "zz 700", PRIOR_1053),
    ("draft", "devagent -- 42 fail", PRIOR_1053),
    ("draft", "devagent fix 42", PRIOR_1053),
    ("draft", "devagent \u0664\u0662", PRIOR_1053),                    # digits, but not ASCII ones
    ("park", "devagent --reason 42", PRIOR_1053),
    ("where", "devagent 7", PRIOR_1053),
    ("stuck", "devagent 42", PRIOR_1053),
    ("answer", "devagent 42", PRIOR_1053),
    ("launch", "devagent 700", PRIOR_1053),
    ("depends", "5 on 7", PRIOR_1053),
    ("draft", "1", PRIOR_1053),                                        # the current issue
])
def test_typed_pair_bare_number(name, args, expected):
    assert _pair_after(name, args) == expected


FORK_1053 = ("devagent", "Issue-Fork-249")


@pytest.mark.parametrize("name,args,expected", [
    ("redmr", "devagent 249 --fork", FORK_1053),
    ("implement", "devagent 249", FORK_1053),       # issue-resolve.sh refuses a number that both sources have
    ("draft", "249 --fork", FORK_1053),
    ("draft", "249", FORK_1053),
    ("history", "249 --project=devagent", FORK_1053),
    ("draft", "Issue-Fork-249 like --project=foo-2", FORK_1053),   # note text after a full fork id too
    # Another issue than the one in force.
    ("redmr", "devagent 249 --origin", ("devagent", "Issue-249")),
    ("draft", "249 --origin", (NP, "Issue-249")),
    ("redmr", "gantry 249 --fork", ("gantry", "Issue-Fork-249")),
    ("redmr", "devagent 49 --fork", ("devagent", "Issue-Fork-49")),
    ("redmr", "devagent 1249", ("devagent", "Issue-1249")),
    ("redmr", "devagent Issue-249", ("devagent", "Issue-249")),
])
def test_bare_number_keeps_the_pair_that_has_it(name, args, expected):
    """A bare number that is the number of the project's issue in force does not move a fork issue's pair."""
    assert cr._typed_pair(name, tuple(args.split()), FORK_1053, "s0", KNOWN_1053)[0] == expected


ISSUE_SLOT_HINT = re.compile(r"(\[project\]|<project>|\[--project P\]) (?:\[issue[ \]]|<issue>)")
# The slot is there, but a bare number does not name this session's issue: answer refuses one (spec 6.1),
# and launch starts another session, so this one stays on its own issue.
NOT_BARE_ISSUE = {"answer", "launch"}


def test_bare_issue_table_matches_the_argument_hints():
    """BARE_ISSUE holds every command whose argument-hint puts the issue right after the project."""
    slots = {}
    for path in [*REPO.glob("commands/*.md"), *REPO.glob("skills/*/SKILL.md")]:
        m = re.search(r"^argument-hint:\s*(.*)$", path.read_text(encoding="utf-8"), re.M)
        for alt in m.group(1).strip().strip("\"'").split(" | ") if m else ():
            hit = ISSUE_SLOT_HINT.match(alt)
            if hit:
                slots[path.parent.name if path.name == "SKILL.md" else path.stem] = int(hit.group(1) == "<project>")
    want = {k: v for k, v in slots.items() if k not in NOT_BARE_ISSUE}
    assert want == cr.BARE_ISSUE, (
        "an argument-hint gained or lost an issue slot: add the command to BARE_ISSUE in scripts/lib/cost-report.py "
        "with its slot (1 when <project> is required, else 0), or to NOT_BARE_ISSUE here with the reason")
    assert NOT_BARE_ISSUE <= set(slots)


@pytest.mark.parametrize("value,rest,expected", [
    ("devagent", ("Issue-700",), ("devagent", "Issue-700")),
    ("devagent", (), PRIOR_1053),
    ("zz", ("Issue-700",), (NP, "Issue-700")),
    ("foo-2", (), (NP, "foo-2")),            # an unknown project shaped like an issue: both forms read it as one
    ("", ("Issue-700",), (NP, "Issue-700")),
], ids=["known+issue", "known", "unknown", "issue-shaped", "empty"])
def test_project_equals_form_reads_as_two_words(value, rest, expected):
    one, two = (f"--project={value}", *rest), ("--project", value, *rest)
    assert _pair_after("resume", one) == _pair_after("resume", two) == expected
    assert cr._typed_hint("resume", one, KNOWN_1053) == cr._typed_hint("resume", two, KNOWN_1053)


def test_docstring_states_the_pair_rules():
    doc = " ".join(cr.__doc__.split())
    assert "bare issue number" in doc and "--project=NAME" in doc
    assert "except in note text after the project or the issue" in doc
    assert "It is Issue-Fork-N when --fork follows it" in doc and "`pulled <id>` line" in doc   # #891


PULL_FORMS = Path(__file__).resolve().parent / "fixtures" / "pull-forms.tsv"


def _pull_forms():
    """The rows of the shared pull argv table (#1099); tests/pull.bats reads the same file."""
    rows = []
    for line in PULL_FORMS.read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        args, outcome = line.split("\t")
        rows.append((args, outcome))
    return rows


def test_pull_forms_table_is_whole():
    assert len(_pull_forms()) == 21


@pytest.mark.parametrize("args,outcome", _pull_forms(), ids=[a for a, _ in _pull_forms()])
def test_pull_form_matches_pull_sh(tmp_path, args, outcome):
    _config(["alpha", "beta"])
    prior = ("alpha", "Issue-4")
    rows, _ = cr.collect([_one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
        _typed("pull", args),
        _call("c2", _usage(inp=1)),
    ])], None)
    if outcome == "reject":
        assert set(rows) == {prior}
    else:
        source, n = outcome.split()
        issue = f"Issue-Fork-{n}" if source == "fork" else f"Issue-{n}"   # default: no pulled line here (#891)
        assert set(rows) == {prior, ("volk", issue)}


@pytest.mark.parametrize("args,old,issue", [
    ("beta 7", "beta origin 7", "Issue-7"),
    ("beta 7 --origin", "beta origin 7", "Issue-7"),
    ("beta 7 --fork", "beta fork 7", "Issue-Fork-7"),
    ("beta --fork 7", "beta fork 7", "Issue-Fork-7"),
])
def test_new_form_pull_keys_like_old_form(tmp_path, args, old, issue):
    _config(["alpha", "beta"])
    keys = {}
    for i, a in enumerate((args, old)):
        d = tmp_path / f"r{i}"
        d.mkdir()
        rows, _ = cr.collect([_one(d, [
            *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
            _call("c1", _usage(inp=1)),
            _typed("pull", a),
            _call("c2", _usage(inp=1)),
        ])], None)
        keys[a] = set(rows) - {("alpha", "Issue-4")}
    assert keys[args] == keys[old] == {("beta", issue)}


# --- Task 3: CLI, filters, transcript dirs ----------------------------------

def _lines(text):
    return [line for line in text.splitlines() if line]


def test_cli_project_filter_reports_one_project(tmp_path):
    d = _ac1_fixture(tmp_path)
    run = _cli("--transcripts", d, "--project", "alpha", "--issue", "Issue-4", "--summary")
    assert run.returncode == 0, run.stderr
    out = _lines(run.stdout)
    assert len(out) == 1
    assert out[0].startswith("alpha/Issue-4: ")
    assert "over 1 session(s)" in out[0]
    run = _cli("--transcripts", d, "--project", "beta", "--issue", "Issue-4", "--summary")
    assert run.returncode == 0, run.stderr
    out = _lines(run.stdout)
    assert len(out) == 1
    assert out[0].startswith("beta/Issue-4: ")
    assert "subagents 0.5M" in out[0]


def test_cli_without_project_prints_one_line_per_pair(tmp_path):
    run = _cli("--transcripts", _ac1_fixture(tmp_path), "--issue", "Issue-4", "--summary")
    assert run.returncode == 0, run.stderr
    out = _lines(run.stdout)
    assert len(out) == 2
    assert {line.split(": ", 1)[0] for line in out} == {"alpha/Issue-4", "beta/Issue-4"}


def _alpha_session(d, mtime=1_000_000):
    _write(d / "A.jsonl", [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("am1", _usage(inp=100)),
    ], mtime=mtime)


def _draft_session(d, mtime=2_000_000):
    _write(d / "C.jsonl", [_typed("draft", "Issue-4"), _call("cm1", _usage(inp=30))], mtime=mtime)


def test_cli_unattributed_side_line_and_hint(tmp_path):
    both = tmp_path / "both"
    _alpha_session(both)
    _draft_session(both)
    run = _cli("--transcripts", both, "--project", "alpha", "--issue", "Issue-4", "--summary")
    assert run.returncode == 0, run.stderr
    out = _lines(run.stdout)
    assert len(out) == 2
    assert out[0].startswith("alpha/Issue-4: ")
    assert out[1].startswith("(no project)/Issue-4: ")

    only = tmp_path / "only"
    _draft_session(only)
    run = _cli("--transcripts", only, "--project", "alpha", "--issue", "Issue-4", "--summary")
    assert run.returncode == 1
    assert run.stdout == ""
    err = _lines(run.stderr)
    assert len(err) == 2
    assert err[0] == "cost-report: no calls attributed to alpha/Issue-4"
    assert err[1].startswith("cost-report: hint: (no project)/Issue-4: ")

    empty = tmp_path / "empty"
    empty.mkdir()
    run = _cli("--transcripts", empty, "--project", "alpha", "--issue", "Issue-4", "--summary")
    assert run.returncode == 1
    assert "cost-report: no calls attributed to alpha/Issue-4" in run.stderr
    assert "hint:" not in run.stderr


def test_cli_project_without_issue_hides_unattributed_rows(tmp_path):
    d = tmp_path / "mixed"
    _alpha_session(d)
    _draft_session(d)
    _write(d / "E.jsonl", [_call("em1", _usage(inp=1))], mtime=3_000_000)
    run = _cli("--transcripts", d, "--project", "alpha", "--summary")
    assert run.returncode == 0, run.stderr
    out = _lines(run.stdout)
    assert out
    assert all(line.startswith("alpha/") for line in out)
    run = _cli("--transcripts", d, "--project", "nobody", "--summary")
    assert run.returncode == 1
    assert run.stderr.strip() == "cost-report: no calls attributed to project nobody"


def test_cli_project_scans_every_transcript_dir(tmp_path):
    root = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects"
    slug = _cwd_slug()
    for name, sess in ((slug, "A"), ("Y", "B")):
        _write(root / name / f"{sess}.jsonl", [
            *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
            _call(f"{sess}m1", _usage(inp=10)),
        ])
    y = root / "Y"

    def sessions_of(*args):
        run = _cli(*args)
        assert run.returncode == 0, (args, run.stderr)
        m = re.search(r"over (\d+) session\(s\)", run.stdout)
        assert m, (args, run.stdout)
        return int(m.group(1))

    assert sessions_of("--project", "alpha", "--issue", "Issue-4", "--summary") == 2
    assert sessions_of("--issue", "Issue-4", "--summary") == 1
    assert sessions_of("--all-dirs", "--issue", "Issue-4", "--summary") == 2
    assert sessions_of("--transcripts", y, "--project", "alpha") == 1
    assert sessions_of("--all-dirs", "--transcripts", y, "--issue", "Issue-4", "--summary") == 1
    assert sessions_of("--all-dirs", "--project", "alpha", "--issue", "Issue-4", "--summary") == 2


def test_cli_rejects_empty_project(tmp_path):
    run = _cli("--transcripts", _ac1_fixture(tmp_path), "--project", "", "--summary")
    assert run.returncode == 2
    assert run.stdout == ""
    assert "argument --project" in run.stderr


def test_default_dirs_matches_the_cwd_slug_case_insensitively(tmp_path):
    """Preservation guard for the sibling lanes importer (inverse born-red)."""
    root = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects"
    slug = _cwd_slug()
    (root / slug).mkdir(parents=True)
    result = cr.default_dirs()
    assert isinstance(result, list)
    assert set(result) == {root / slug}
    # Flip the first LETTER: a POSIX slug starts with '-', which has no case.
    i = next(n for n, ch in enumerate(slug) if ch.isalpha())
    flipped = slug[:i] + slug[i].swapcase() + slug[i + 1:]
    if os.path.normcase(flipped) == os.path.normcase(slug):
        pytest.skip("case-insensitive filesystem: the case-flip leg cannot be built")
    try:
        (root / flipped).mkdir()
    except FileExistsError:
        pytest.skip("case-insensitive filesystem: the case-flip leg cannot be built")
    result = cr.default_dirs()
    assert isinstance(result, list)
    assert set(result) == {root / slug, root / flipped}


def test_cli_every_line_names_its_pair(tmp_path):
    d = tmp_path / "s"
    _write(d / "s.jsonl", [
        _call("c0", _usage(inp=1)),
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
        _call("c1", _usage(inp=1)),
    ])
    run = _cli("--transcripts", d, "--summary")
    assert run.returncode == 0, run.stderr
    out = _lines(run.stdout)
    assert len(out) == 2
    assert any(line.startswith("(no project)/(no issue): ") for line in out)
    assert any(line.startswith("alpha/Issue-4: ") for line in out)


# --- Task 4: memory (AC13) --------------------------------------------------

FILLER = "x" * 65536


def _big_session(path, mb, filler=FILLER, stamp=False, bash=False):
    """Stream a transcript of about `mb` MB to `path`; return the number of counted calls.

    stamp=True gives every record a timestamp (+1 s per record) and a uuid (#733).
    bash=True gives every block a Bash tool_use that its result answers (#1167).
    """
    target = mb * 2**20
    blocks = 0
    n = itertools.count()

    def put(f, r):
        r = {**r, "cwd": "/work/big"}   # a constant cwd: the per-bucket cwd field is exercised (#732)
        if stamp:
            r = _at(r, next(n) / 60)
        f.write(json.dumps(r) + "\n")

    with open(path, "w", encoding="utf-8") as f:
        for r in _dispatch("b0", "alpha", "Issue-4", 9, "implement", "d0"):
            put(f, r)
        while f.tell() < target:
            tools = [_tool(f"k{blocks}", "Skill", skill="devagent:quality")] if blocks % 16 == 0 else []
            if bash:   # #1167: one Bash call per block, answered by the block's result
                tools.append(_tool(f"r{blocks}", "Bash", command="bats tests/x.bats"))
            put(f, _call(f"m{blocks}", _usage(read=1), *tools))
            put(f, _result(f"r{blocks}", filler))
            blocks += 1
    return blocks


def test_memory_does_not_grow_with_transcript_size(tmp_path):
    mb = int(os.environ.get("DEVAGENT_COST_REPORT_MEMORY_MB", "32"))
    d = tmp_path / "big"
    d.mkdir()
    path = d / "big.jsonl"
    try:
        blocks = _big_session(path, mb)
        size = path.stat().st_size
        tracemalloc.start()
        try:
            rows, _ = cr.collect([d], None)
            peak = tracemalloc.get_traced_memory()[1]
        finally:
            tracemalloc.stop()
        print(f"memory: {mb} MB requested, {size} bytes, {blocks} calls, peak {peak} bytes")
        assert peak < 200 * 2**20
        assert peak < size / 4
        assert _calls(rows, ("alpha", "Issue-4")) == blocks
    finally:
        path.unlink(missing_ok=True)


# --- Issue-731: archive reader, global dedupe, sessions, workflow agents, --json --

def _gz(path, records, members=2, mtime=None):
    """Write records as a .jsonl.gz of `members` gzip members (the archiver's append shape)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = [json.dumps(r) + "\n" for r in records]
    cut = max(1, len(lines) // members) if members > 1 else len(lines)
    chunks = [lines[:cut], lines[cut:]] if members > 1 else [lines]
    with open(path, "wb") as f:
        for chunk in chunks:
            f.write(gzip.compress("".join(chunk).encode("utf-8"), mtime=0))
    if mtime is not None:
        os.utime(path, (mtime, mtime))


def _sid(records, sid):
    """Stamp every record with Claude Code's sessionId field."""
    return [{**r, "sessionId": sid} for r in records]


def _pair_records(project, issue, mid, inp=10, tid="b1"):
    return [*_dispatch(tid, project, issue, 9, "implement", "d" + mid), _call(mid, _usage(inp=inp))]


def _rows_equal(a, b):
    def flat(rows):
        return {k: {s: (r.calls, r.peak, r.main, r.sub) for s, r in v.items()} for k, v in rows.items()}
    return flat(a) == flat(b)


def test_gz_session_reads_like_jsonl(tmp_path):
    recs = [*_pair_records("alpha", "Issue-4", "m1"), _call("m2", _usage(read=50)), _call("m3", _usage(out=2))]
    _write(tmp_path / "plain" / "S.jsonl", recs)
    _gz(tmp_path / "gz" / "S.jsonl.gz", recs)
    a, sa = cr.collect([tmp_path / "plain"], None)
    b, sb = cr.collect([tmp_path / "gz"], None)
    assert a and _rows_equal(a, b)
    assert sa == sb


def _gz_session_with_agent(d, name):
    _gz(d / name, [*_pair_records("alpha", "Issue-4", "m1"),
                   _call("m2", _usage(inp=1), _tool("a1", "Agent", description="x"))])
    _gz(d / "S" / "subagents" / "agent-a.jsonl.gz", [_call("s1", _usage(out=10))], members=1)
    (d / "S" / "subagents" / "agent-a.meta.json").write_text(json.dumps({"toolUseId": "a1"}), encoding="utf-8")


def test_gz_subagent_is_found_beside_gz_session(tmp_path):
    _gz_session_with_agent(tmp_path / "gz", "S.jsonl.gz")
    rows, _ = cr.collect([tmp_path / "gz"], None)
    assert rows[("alpha", "Issue-4")]["implement"].sub == 50


def test_diverged_copy_reads_the_session_subagents(tmp_path):
    _gz_session_with_agent(tmp_path / "gz", "S.ab12cd.jsonl.gz")
    rows, _ = cr.collect([tmp_path / "gz"], None)
    assert rows[("alpha", "Issue-4")]["implement"].sub == 50


def test_message_id_counted_once_across_files(tmp_path):
    recs = _pair_records("alpha", "Issue-4", "m1", inp=7)
    _write(tmp_path / "x" / "S1.jsonl", recs, mtime=1_000_000)
    _write(tmp_path / "y" / "S2.jsonl", recs, mtime=2_000_000)
    rows, _ = cr.collect([tmp_path / "x", tmp_path / "y"], None)
    assert _calls(rows, ("alpha", "Issue-4")) == 1
    assert sum(r.main for r in rows[("alpha", "Issue-4")].values()) == 7


def test_subagent_message_id_counted_once_across_files(tmp_path):
    for name, mt in (("x", 1_000_000), ("y", 2_000_000)):
        s = tmp_path / name / "S.jsonl"
        _write(s, [*_pair_records("alpha", "Issue-4", "m1"),
                   _call("m2", _usage(inp=1), _tool("a1", "Agent", description="x"))], mtime=mt)
        # Two usages for one id within the file: the LAST wins (out=10 -> 50).
        _subagent(s, "agent-a", "a1", [_call("s1", _usage(out=1)), _call("s1", _usage(out=10))])
    rows, _ = cr.collect([tmp_path / "x", tmp_path / "y"], None)
    assert sum(r.sub for r in rows[("alpha", "Issue-4")].values()) == 50


def test_sessions_counted_by_session_id(tmp_path):
    recs = _sid(_pair_records("alpha", "Issue-4", "m1"), "S")
    _write(tmp_path / "x" / "S.jsonl", recs, mtime=1_000_000)
    _gz(tmp_path / "y" / "S.ab12cd.jsonl.gz", recs + _sid([_call("m9", _usage(inp=1))], "S"), mtime=2_000_000)
    # A copy under another file name (a stem that is not the session) is the same session.
    _write(tmp_path / "w" / "S-copy.jsonl", recs + _sid([_call("m8", _usage(inp=1))], "S"), mtime=3_000_000)
    _, sessions = cr.collect([tmp_path / "x", tmp_path / "y", tmp_path / "w"], None)
    assert sessions[("alpha", "Issue-4")] == {"S"}
    # No sessionId: the session key (the name before the first '.').
    _write(tmp_path / "z" / "T.jsonl", _pair_records("beta", "Issue-5", "n1"))
    _, sessions = cr.collect([tmp_path / "z"], None)
    assert sessions[("beta", "Issue-5")] == {"T"}


WF = "wf_1a2b3c4d-5e6"


def _workflow_session(d, gz, run_id=WF, stamp=False):
    """stamp=True (#733): main records at minutes 0-5, the agent's two calls at 4 and 5."""
    main = _sid([
        *_pair_records("alpha", "Issue-4", "m1"),
        _call("m2", _usage(inp=1), _tool("w1", "Workflow", script="x")),
        _result("w1", f"Workflow started.\nRun ID: {run_id}\nTask: t1"),
        _call("m3", _usage(inp=1)),
    ], "S")
    wdir = d / "S" / "subagents" / "workflows" / WF
    agent = [_call("w-1", _usage(out=20)), _call("w-2", _usage(out=2))]
    if stamp:
        main = [_at(r, i) for i, r in enumerate(main)]
        agent = [_at(r, 4 + i) for i, r in enumerate(agent)]
    journal = [{"type": "assistant", "message": {"id": "j1", "usage": _usage(out=1000)}}]
    if gz:
        _gz(d / "S.jsonl.gz", main)
        _gz(wdir / "agent-w.jsonl.gz", agent, members=1)
        _gz(wdir / "journal.jsonl.gz", journal, members=1)
    else:
        _write(d / "S.jsonl", main)
        _write(wdir / "agent-w.jsonl", agent)
        _write(wdir / "journal.jsonl", journal)
    (wdir / "agent-w.meta.json").write_text(json.dumps({"agentType": "general-purpose"}), encoding="utf-8")


@pytest.mark.parametrize("gz", [False, True], ids=["live", "gz"])
def test_workflow_agent_counted_under_its_session(tmp_path, gz):
    d = tmp_path / "d"
    _workflow_session(d, gz)
    rows, sessions = cr.collect([d], None)
    p = ("alpha", "Issue-4")
    assert rows[p]["implement"].sub == 110
    assert sum(r.sub for steps in rows.values() for r in steps.values()) == 110
    assert sessions[p] == {"S"}
    # No matching Run ID: the agent falls to (no project)/(no issue).
    d2 = tmp_path / "d2"
    _workflow_session(d2, gz, run_id="wf_00000000-000")
    rows, _ = cr.collect([d2], None)
    assert rows[(NP, NI)][cr.NO_STEP].sub == 110
    assert sum(r.sub for r in rows[("alpha", "Issue-4")].values()) == 0


def test_journal_jsonl_is_not_counted(tmp_path):
    d = tmp_path / "d"
    _workflow_session(d, gz=False)
    rows, _ = cr.collect([d], None)
    assert sum(r.sub for steps in rows.values() for r in steps.values()) == 110   # not 110 + 5000


def test_torn_gz_keeps_the_lines_before_the_tear(tmp_path):
    d = tmp_path / "gz"
    recs = [*_pair_records("alpha", "Issue-4", "m1")] + [_call(f"c{i}", _usage(inp=1)) for i in range(40)]
    p = d / "S.jsonl.gz"
    _gz(p, recs)
    p.write_bytes(p.read_bytes()[:-10])
    run = _cli("--transcripts", d, "--summary")
    assert run.returncode == 0, run.stderr
    m = re.search(r"(\d+) calls", run.stdout)
    assert m and 20 <= int(m.group(1)) < 41
    err = run.stderr.splitlines()
    assert len(err) == 1 and err[0].startswith(f"cost-report: truncated {p} (")


def test_equal_mtimes_order_by_session_key(tmp_path):
    _write(tmp_path / "x" / "B.jsonl", _pair_records("beta", "Issue-2", "b1"), mtime=1_000_000)
    _write(tmp_path / "y" / "A.jsonl", _pair_records("alpha", "Issue-1", "a1"), mtime=1_000_000)
    rows, _ = cr.collect([tmp_path / "x", tmp_path / "y"], None)
    assert list(rows) == [("alpha", "Issue-1"), ("beta", "Issue-2")]


def test_cli_archive_reads_every_host_and_cwd_partition(tmp_path):
    a = tmp_path / "store"
    _gz(a / "h1" / "x" / "S1.jsonl.gz", _pair_records("alpha", "Issue-1", "a1"))
    _gz(a / "h2" / "y" / "S2.jsonl.gz", _pair_records("beta", "Issue-2", "b1"))
    (a / "h1" / "manifest.jsonl").write_text("{}\n", encoding="utf-8")
    (a / "h1" / "last-run").write_text("2026-11-07T00:00:00Z\n", encoding="utf-8")
    run = _cli("--archive", a, "--summary")
    assert run.returncode == 0, run.stderr
    assert {ln.split(": ", 1)[0] for ln in _lines(run.stdout)} == {"alpha/Issue-1", "beta/Issue-2"}


@pytest.mark.parametrize("extra,live_seen", [
    ((), False), (("--all-dirs",), True), (("--project", "live"), True), (("--transcripts", "LIVE"), True),
], ids=["alone", "all-dirs", "project", "transcripts"])
def test_cli_archive_flag_grammar(tmp_path, extra, live_seen):
    root = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects"
    _write(root / _cwd_slug() / "L.jsonl", _pair_records("live", "Issue-9", "l1"))
    a = tmp_path / "store"
    _gz(a / "h1" / "x" / "S1.jsonl.gz", _pair_records("live", "Issue-1", "a1"))
    args = [str(root / _cwd_slug()) if x == "LIVE" else x for x in extra]
    run = _cli("--archive", a, *args, "--summary")
    assert run.returncode == 0, run.stderr
    heads = {ln.split(": ", 1)[0] for ln in _lines(run.stdout)}
    assert "live/Issue-1" in heads
    assert ("live/Issue-9" in heads) is live_seen


def test_cli_archive_missing_or_empty(tmp_path):
    missing = tmp_path / "nope"
    run = _cli("--archive", missing, "--summary")
    assert run.returncode == 2
    assert run.stderr.strip() == f"cost-report: no archive dir {missing}"
    empty = tmp_path / "empty"
    empty.mkdir()
    root = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects"
    run = _cli("--archive", empty, "--summary")
    assert run.returncode == 2
    assert run.stderr.strip() == f"cost-report: no transcript dir under {root} or archive {empty}"


JSON_KEYS = {"calls", "issue", "main", "peak_context", "project", "raw", "sessions", "sources", "subagents", "total"}


def test_cli_json_shape(tmp_path):
    d = _ac1_fixture(tmp_path)
    run = _cli("--transcripts", d, "--json")
    assert run.returncode == 0, run.stderr
    objs = [json.loads(ln) for ln in _lines(run.stdout)]
    assert len(objs) == 2
    rows, sessions = cr.collect([d], None)
    for o in objs:
        assert set(o) == JSON_KEYS
        steps = rows[(o["project"], o["issue"])]
        main = sum(r.main for r in steps.values())
        sub = sum(r.sub for r in steps.values())
        assert o["calls"] == sum(r.calls for r in steps.values())
        assert o["main"] == round(main, 2) and o["subagents"] == round(sub, 2)
        assert o["total"] == round(main + sub, 2)
        assert o["peak_context"] == max(r.peak for r in steps.values())
        assert o["sessions"] == len(sessions[(o["project"], o["issue"])])
        assert all(set(s) == {"cwd_slug", "host", "session"} and s["host"] == "local" for s in o["sources"])
    assert list(json.loads(_lines(run.stdout)[0])) == sorted(JSON_KEYS)
    assert _cli("--transcripts", d, "--json").stdout == run.stdout   # byte-identical reruns
    bad = _cli("--transcripts", d, "--json", "--summary")
    assert bad.returncode == 2


def test_cli_json_lists_sources_once_per_host(tmp_path):
    root = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects"
    recs = _sid(_pair_records("alpha", "Issue-4", "m1", inp=3), "S")
    _write(root / "c--src-x" / "S.jsonl", recs, mtime=1_000_000)
    a = tmp_path / "store"
    for h in ("h1", "h2"):
        _gz(a / h / "c--src-x" / "S.jsonl.gz", recs, mtime=1_000_000)
    run = _cli("--archive", a, "--all-dirs", "--json")
    assert run.returncode == 0, run.stderr
    (o,) = [json.loads(ln) for ln in _lines(run.stdout)]
    assert o["calls"] == 1 and o["main"] == 3 and o["sessions"] == 1
    assert o["sources"] == [{"cwd_slug": "c--src-x", "host": h, "session": "S"} for h in ("h1", "h2", "local")]


# --- Issue-733: agent time and operator time (--time) ------------------------
# Every expected figure below is hand-computed from the fixture's minute offsets
# (pothole L199): none is derived by calling cr.

T0 = datetime(2026, 10, 1, tzinfo=timezone.utc)
_UIDS = itertools.count(1)


def _at(rec, minutes, uid=None):
    """A copy of rec stamped T0 + minutes (millisecond Z form) with a uuid (default: the next counter value)."""
    ts = (T0 + timedelta(seconds=round(minutes * 60, 3))).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    return {**rec, "timestamp": ts, "uuid": uid or str(uuid.UUID(int=next(_UIDS)))}


def _str(text, **extra):
    """A user record whose content is a plain string and which has no origin."""
    return {"type": "user", "message": {"role": "user", "content": text}, **extra}


def _human(text):
    return _str(text, origin={"kind": "human"})


def _notify(tid=None):
    body = "<task-notification>\n" + (f"<tool-use-id>{tid}</tool-use-id>\n" if tid else "") + "<status>completed</status>\n</task-notification>"
    return _str(body, origin={"kind": "task-notification"})


def _peer():
    return _str("a message from another session", origin={"kind": "peer"})


def _perm(tid, source):
    return {**_result(tid, "ok"), "permissionDecision": {"decision": "accept", "source": source}}


def _end(mid, usage=None):
    return {"type": "assistant", "message": {"id": mid, "usage": usage, "stop_reason": "end_turn",
                                             "content": [{"type": "text", "text": "done"}]}}


def _attach():
    return {"type": "attachment", "attachment": {"type": "edited_text_file"}}


def _queue(op):
    return {"type": "queue-operation", "operation": op}


def _times(dirs, **rules):
    """{pair: TimeAcc} for dirs under the given rules (seconds; defaults 300 / 3600 / 900)."""
    out = {}
    cr.collect(list(dirs), None, timing=cr.TimeRules(**rules), times=out)
    return out


def _tv(acc):
    """A TimeAcc's figures: (wall, busy, operator, events, returns, fallback)."""
    return (acc.wall(), acc.busy, acc.operator, acc.events, acc.returns, acc.fallback)


def _timed(tmp_path, records, name="t", **rules):
    """Write one stamped session and return the (no project)/(no issue) TimeAcc."""
    d = _one(tmp_path, records, name=name)
    return _times([d], **rules)[(NP, NI)]


def _time_records():
    """The main session and its one subagent for _time_fixture, stamped at these minutes:

    main  0 next.sh call (no usage)   1 dispatch alpha/Issue-4 (charged to START)
          2 m1 end_turn               5 human (operator 180)
          6 m2 calls Bash t1          8 user_temporary permission for t1 (operator 120)
          9 m3 launches Agent a1     10 a1's result (linked: a subagent file exists)
         11 m4                       14 m5 end_turn (a 3-min non-tool interval: busy at idle_gap 5, not 2)
         15 task-notification        16 peer
         17 m6 end_turn              18 attachment, queue-operation (skipped)
         19 no-origin string (fallback; operator 120)   20 m7 end_turn
         23 typed pull beta origin 5 (operator 180, still alpha)
         24 m8 end_turn (beta)      100 human (beta: a return after absence)   101 m9 end_turn
    agent 9 plain-string prompt     10 s1 end_turn

    Default rules: alpha busy 720 (main 660 + agent 60), wall 720, operator 600,
    4 events, 0 returns, 1 fallback; beta busy 120, wall 120, operator 0, 1 event,
    1 return, 0 fallback. At idle_gap 2 min alpha's wall and busy are 540.
    """
    main = [
        _at(_call("d1", None, _tool("b1", "Bash", command='bash "x/scripts/next.sh" alpha --auto')), 0),
        _at(_result("b1", "dispatch: alpha/Issue-4 — step 9 (implement), skill-backed"), 1),
        _at(_end("m1", _usage(inp=100)), 2),
        _at(_human("please continue"), 5),
        _at(_call("m2", _usage(inp=10), _tool("t1", "Bash", command="ls")), 6),
        _at(_perm("t1", "user_temporary"), 8),
        _at(_call("m3", _usage(inp=10), _tool("a1", "Agent", description="x")), 9),
        _at(_result("a1", "agent finished"), 10),
        _at(_call("m4", _usage(inp=10)), 11),
        _at(_end("m5", _usage(inp=1)), 14),
        _at(_notify(), 15),
        _at(_peer(), 16),
        _at(_end("m6", _usage(inp=1)), 17),
        _at(_attach(), 18),
        _at(_queue("enqueue"), 18),
        _at(_str("fix the typo"), 19),
        _at(_end("m7", _usage(inp=1)), 20),
        _at({**_typed("pull", "beta origin 5"), "origin": {"kind": "human"}}, 23),
        _at(_end("m8", _usage(inp=7)), 24),
        _at(_human("back again"), 100),
        _at(_end("m9", _usage(inp=3)), 101),
    ]
    agent = [_at(_str("do the thing"), 9), _at(_end("s1", _usage(out=10)), 10)]
    return main, agent


def _time_fixture(d, gz=False, compact=False):
    """Write _time_records() to d/S.jsonl (or .jsonl.gz, or compact JSON) with agent-x linked to a1; return d."""
    main, agent = _time_records()
    sub = d / "S" / "subagents" / "agent-x.jsonl"
    if gz:
        _gz(d / "S.jsonl.gz", main)
        _gz(sub.with_name("agent-x.jsonl.gz"), agent, members=1)
    else:
        _write(d / "S.jsonl", main, compact=compact)
        _write(sub, agent, compact=compact)
    sub.with_name("agent-x.meta.json").write_text(json.dumps({"toolUseId": "a1"}), encoding="utf-8")
    return d


# Task 2: captured on the unfixed tree (b9475f8's cost-report.py) by
# analysis/2026-11-08-t1-golden-green-at-head.txt; never from new code.
GOLDEN_FULL = (
    "Token cost by step, from <DIR>\n"
    "input-token equivalents, weighted by price vs base input: cache read 0.1, cache write 1.25 (5m) / 2 (1h), output 5\n"
    "\n"
    "alpha/Issue-4: 0.0M input-token equivalents over 1 session(s), 7 calls, peak context 0K (main 0.0M, subagents 0.0M)\n"
    "  step                   calls  peak ctx   main M   sub M  total M  share\n"
    "  implement                  7        0K     0.00    0.00     0.00   100%\n"
    "\n"
    "beta/Issue-5: 0.0M input-token equivalents over 1 session(s), 2 calls, peak context 0K (main 0.0M, subagents 0.0M)\n"
    "  step                   calls  peak ctx   main M   sub M  total M  share\n"
    "  pull                       2        0K     0.00    0.00     0.00   100%\n"
)
GOLDEN_SUMMARY = (
    "alpha/Issue-4: 0.0M input-token equivalents over 1 session(s), 7 calls, peak context 0K (main 0.0M, subagents 0.0M)\n"
    "beta/Issue-5: 0.0M input-token equivalents over 1 session(s), 2 calls, peak context 0K (main 0.0M, subagents 0.0M)\n"
)
GOLDEN_JSON = (
    '{"calls": 7, "issue": "Issue-4", "main": 133.0, "peak_context": 100, "project": "alpha", "sessions": 1, '
    '"sources": [{"cwd_slug": "timefix", "host": "local", "session": "S"}], "subagents": 50.0, "total": 183.0}\n'
    '{"calls": 2, "issue": "Issue-5", "main": 10.0, "peak_context": 7, "project": "beta", "sessions": 1, '
    '"sources": [{"cwd_slug": "timefix", "host": "local", "session": "S"}], "subagents": 0.0, "total": 10.0}\n'
)


def _without_raw(stdout):
    """--json lines with the #735 "raw" key dropped, re-serialised as cost-report does: the pre-#735 bytes."""
    out = []
    for ln in stdout.splitlines():
        o = json.loads(ln)
        o.pop("raw")
        out.append(json.dumps(o, sort_keys=True) + "\n")
    return "".join(out)


def test_cli_output_without_time_is_unchanged(tmp_path):
    d = _time_fixture(tmp_path / "timefix")
    full = _cli("--transcripts", d)
    summary = _cli("--transcripts", d, "--summary")
    js = _cli("--transcripts", d, "--json")
    assert (full.returncode, summary.returncode, js.returncode) == (0, 0, 0)
    assert full.stdout.replace(str(d), "<DIR>") == GOLDEN_FULL
    assert summary.stdout == GOLDEN_SUMMARY
    assert _without_raw(js.stdout) == GOLDEN_JSON


# Task 3: one test per rule AC (defaults 5 / 60 / 15 min).

def _bash(mid, tid):
    return _call(mid, None, _tool(tid, "Bash", command="x"))


def _agent(mid, tid, inp=None):
    return _call(mid, _usage(inp=inp) if inp else None, _tool(tid, "Agent", description="x"))


@pytest.mark.parametrize("gap,busy", [(4, 240), (5, 300), (6, 0)])   # a gap equal to the cap counts
def test_time_idle_gap_is_all_or_nothing(tmp_path, gap, busy):
    acc = _timed(tmp_path, [_at(_call("c1", None), 0), _at(_call("c2", None), gap)])
    assert acc.busy == busy and acc.wall() == busy


@pytest.mark.parametrize("gap,busy", [(50, 3000), (60, 3600), (70, 0)])
def test_time_tool_wait_bounded_by_tool_gap(tmp_path, gap, busy):
    acc = _timed(tmp_path, [_at(_bash("c1", "t1"), 0), _at(_result("t1", "ok"), gap)])
    assert acc.busy == busy and acc.wall() == busy


def test_time_task_notification_wait_is_busy(tmp_path):
    acc = _timed(tmp_path, [_at(_end("e1"), 0), _at(_notify(), 40)])
    assert acc.busy == 2400 and acc.events == 0


def test_time_gap_ending_in_human_message_is_not_agent_time(tmp_path):
    acc = _timed(tmp_path, [_at(_end("e1"), 0), _at(_human("go on"), 3)])
    assert acc.busy == 0 and acc.wall() == 0
    assert (acc.operator, acc.events, acc.returns) == (180, 1, 0)


def test_time_attachment_does_not_split_interval(tmp_path):
    acc = _timed(tmp_path, [
        _at(_bash("c1", "t1"), 0), _at(_attach(), 4), _at(_queue("enqueue"), 5), _at(_result("t1", "ok"), 50),
    ])
    assert acc.busy == 3000


def test_time_parallel_subagents_wall_10_busy_20(tmp_path):
    d = _one(tmp_path, [
        _at(_agent("c1", "a1"), 0), _at(_agent("c2", "a2"), 0),
        _at(_result("a1", "done"), 10), _at(_result("a2", "done"), 10),
    ])
    for name, tid in (("agent-a", "a1"), ("agent-b", "a2")):
        _subagent(d / "s.jsonl", name, tid,
                  [_at(_str("go"), 0)] + [_at(_call(f"{name}-{m}", None), m) for m in (2, 4, 6, 8, 10)])
    acc = _times([d])[(NP, NI)]
    assert acc.wall() == 600
    assert acc.busy == 1200


def test_time_operator_latency_charged_to_prior_pair(tmp_path):
    d = _one(tmp_path, [
        *(_at(r, m) for r, m in zip(_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"), (0, 1))),
        _at(_end("e1", _usage(inp=1)), 10),
        _at(_human("<command-name>/devagent:pull</command-name>\n<command-args>beta origin 5</command-args>"), 13),
        _at(_end("e2", _usage(inp=1)), 14),
    ])
    times = {}
    rows, _ = cr.collect([d], None, timing=cr.TimeRules(), times=times)
    alpha, beta = times[("alpha", "Issue-4")], times[("beta", "Issue-5")]
    assert (alpha.operator, alpha.events) == (180, 1)
    assert (beta.operator, beta.events, beta.busy) == (0, 0, 60)
    assert ("beta", "Issue-5") in rows


def test_time_return_after_absence_adds_zero(tmp_path):
    acc = _timed(tmp_path, [_at(_end("e1"), 0), _at(_human("back"), 120)], name="a")
    assert (acc.operator, acc.events, acc.returns) == (0, 1, 1)
    # At exactly attention_cap the latency still counts.
    acc = _timed(tmp_path, [_at(_end("e1"), 0), _at(_human("back"), 15)], name="b")
    assert (acc.operator, acc.events, acc.returns) == (900, 1, 0)


def test_time_task_notification_and_peer_are_not_operator_events(tmp_path):
    acc = _timed(tmp_path, [_at(_end("e1"), 0), _at(_notify(), 3), _at(_peer(), 4)])
    assert (acc.events, acc.operator, acc.returns, acc.fallback) == (0, 0, 0, 0)


@pytest.mark.parametrize("gap,busy", [(20, 0), (4, 240)])
def test_time_peer_after_end_turn_is_idle_rule(tmp_path, gap, busy):
    acc = _timed(tmp_path, [_at(_end("e1"), 0), _at(_peer(), gap)])
    assert acc.busy == busy and acc.events == 0


@pytest.mark.parametrize("source,events,operator,busy", [("user_temporary", 1, 120, 0), ("config", 0, 0, 120)])
def test_time_user_temporary_permission_is_operator_event(tmp_path, source, events, operator, busy):
    acc = _timed(tmp_path, [_at(_bash("c1", "t1"), 0), _at(_perm("t1", source), 2)])
    assert (acc.events, acc.operator, acc.busy) == (events, operator, busy)


INTERRUPT = {"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": "[Request interrupted by user]"}]}}


def test_time_fallback_classifies_no_origin_main_record(tmp_path):
    # Must trip: a typed plain string after an end_turn counts its latency.
    acc = _timed(tmp_path, [_at(_end("e1"), 0), _at(_str("fix the typo"), 2)], name="a")
    assert (acc.events, acc.fallback, acc.operator) == (1, 1, 120)
    # Must trip: an interrupt mid-turn (after a tool_use record) is an event with 0 latency.
    acc = _timed(tmp_path, [_at(_bash("c1", "t1"), 0), _at(INTERRUPT, 1)], name="b")
    assert (acc.events, acc.fallback, acc.operator) == (1, 1, 0)
    # Must trip: a no-origin typed command.
    acc = _timed(tmp_path, [_at(_end("e1"), 0), _at(_typed("where", "alpha"), 2)], name="c")
    assert (acc.events, acc.fallback, acc.operator) == (1, 1, 120)
    # Must not trip (pothole L135): client-injected and agent-to-agent strings.
    acc = _timed(tmp_path, [
        _at(_end("e1"), 0),
        _at(_str("<task-notification>\n<status>completed</status>\n</task-notification>"), 1),
        _at(_str("Another Claude session sent a message"), 2),
        _at(_str("<local-command-caveat>Caveat: the messages below were generated locally</local-command-caveat>"), 3),
        _at(_str("<local-command-stdout>ok</local-command-stdout>"), 4),
        _at(_str("This session is being continued from a previous conversation.", isCompactSummary=True), 5),
        _at(_str("shown in the transcript only", isVisibleInTranscriptOnly=True), 6),
        _at(_str("Caveat: meta", isMeta=True), 7),
    ], name="d")
    assert (acc.events, acc.fallback, acc.operator) == (0, 0, 0)


def test_time_subagent_prompt_is_no_operator_event(tmp_path):
    d = _one(tmp_path, [_at(_agent("c1", "a1"), 0), _at(_result("a1", "done"), 1)])
    _subagent(d / "s.jsonl", "agent-a", "a1", [_at(_str("do x"), 0), _at(_end("s1"), 2)])
    acc = _times([d])[(NP, NI)]
    assert (acc.events, acc.fallback) == (0, 0)
    assert acc.busy == 120


def test_time_queued_human_message_adds_zero(tmp_path):
    acc = _timed(tmp_path, [_at(_bash("c1", "t1"), 0), _at(_human("also check X"), 3)])
    assert (acc.operator, acc.events, acc.returns) == (0, 1, 0)


# Task 4: engine and edge tests.

def test_time_pending_set_pairs_parallel_tool_results(tmp_path):
    acc = _timed(tmp_path, [
        _at(_bash("c1", "t1"), 0), _at(_bash("c1", "t2"), 0),
        _at(_result("t1", "ok"), 20), _at(_result("t2", "ok"), 30),
    ], name="a")
    assert acc.busy == 1800 and acc.wall() == 1800
    # Control: a result already answered, or never issued, is no wait (a 20-min gap: idle, 0).
    acc = _timed(tmp_path, [
        _at(_bash("c1", "t1"), 0), _at(_result("t1", "ok"), 1),
        _at(_result("t1", "ok again"), 21), _at(_result("zz", "stray"), 41),
    ], name="b")
    assert acc.busy == 60


def test_time_permission_prompt_is_operator_not_agent_time(tmp_path):
    recs = [_at(_bash("c1", "t1"), 0), _at(_perm("t1", "user_temporary"), 50)]
    acc = _timed(tmp_path, recs, name="a")
    assert (acc.busy, acc.wall()) == (0, 0)
    assert (acc.events, acc.operator, acc.returns) == (1, 0, 1)
    acc = _timed(tmp_path, recs, name="b", attention_cap=3600)
    assert (acc.busy, acc.operator, acc.events, acc.returns) == (0, 3000, 1, 0)
    acc = _timed(tmp_path, [_at(_bash("c1", "t1"), 0), _at(_perm("t1", "config"), 50)], name="c")
    assert (acc.busy, acc.events) == (3000, 0)


@pytest.mark.parametrize("tool", ["AskUserQuestion", "ExitPlanMode"])
def test_time_ask_answer_is_operator_not_agent_time(tmp_path, tool):
    ask = _call("c1", None, _tool("q1", tool))
    acc = _timed(tmp_path, [_at(ask, 0), _at(_result("q1", "answer"), 10)], name="a")
    assert (acc.busy, acc.wall()) == (0, 0)
    assert (acc.events, acc.operator, acc.returns, acc.fallback) == (1, 600, 0, 0)
    acc = _timed(tmp_path, [_at(ask, 0), _at(_result("q1", "answer"), 20)], name="b")   # over attention_cap
    assert (acc.busy, acc.events, acc.operator, acc.returns) == (0, 1, 0, 1)


def test_time_does_not_change_cost_rows(tmp_path):
    d = _time_fixture(tmp_path / "timefix")
    a, sa = cr.collect([d], None)
    b, sb = cr.collect([d], None, timing=cr.TimeRules(), times={})
    assert a and _rows_equal(a, b)
    assert sa == sb


@pytest.mark.parametrize("x_first", [True, False])
def test_time_session_copies_count_once(tmp_path, x_first):
    recs = [_at(_end("e1"), 0), _at(_human("hi"), 2), _at(_bash("c1", "t1"), 3), _at(_result("t1", "ok"), 5)]
    tail = [_at(_end("e2"), 6), _at(_human("again"), 8)]
    x, y = tmp_path / "x", tmp_path / "y"
    _write(x / "S.jsonl", recs, mtime=1_000_000 if x_first else 3_000_000)
    _gz(y / "S.jsonl.gz", recs + tail, mtime=2_000_000)
    both = _times([x, y])[(NP, NI)]
    alone = _times([y])[(NP, NI)]
    assert (both.busy, both.operator, both.events) == (240, 240, 2)
    assert _tv(both) == _tv(alone)


def test_time_gz_reads_like_jsonl(tmp_path):
    plain = _times([_time_fixture(tmp_path / "plain")])
    gz = _times([_time_fixture(tmp_path / "gz", gz=True)])
    assert plain and {k: _tv(v) for k, v in plain.items()} == {k: _tv(v) for k, v in gz.items()}


def test_time_reads_compact_json(tmp_path):
    compact = _times([_time_fixture(tmp_path / "compact", compact=True)])
    spaced = _times([_time_fixture(tmp_path / "spaced")])
    assert compact and {k: _tv(v) for k, v in compact.items()} == {k: _tv(v) for k, v in spaced.items()}
    assert compact[("alpha", "Issue-4")].events == 4          # operator records carry no cost marker
    run = _cli("--transcripts", tmp_path / "compact", "--summary", "--time")
    assert run.returncode == 0, run.stderr
    assert ALPHA_TIME in run.stdout and BETA_TIME in run.stdout


def test_time_subagent_copy_torn_mid_read_does_not_hide_a_good_copy(tmp_path, monkeypatch):
    main = [_at(_agent("c1", "a1"), 0), _at(_result("a1", "done"), 10)]
    sub = [_at(_str("go"), 0), _at(_call("s1", None), 2), _at(_call("s2", None), 4), _at(_end("s3"), 6)]
    x, y = tmp_path / "x", tmp_path / "y"
    for d, mtime in ((x, 1_000_000), (y, 2_000_000)):
        _write(d / "S.jsonl", main, mtime=mtime)
        _subagent(d / "S.jsonl", "agent-a", "a1", sub)
    alone = _times([y])[(NP, NI)]
    real = cr.load

    def torn(path, markers=cr.MARKERS, skipped=None):
        """x's subagent file fails after two records (an I/O error mid-read)."""
        for i, d in enumerate(real(path, markers, skipped)):
            if i == 2 and path.name.startswith("agent-") and path.parent.parent.parent.name == "x":
                raise OSError("torn")
            yield d

    monkeypatch.setattr(cr, "load", torn)
    both = _times([x, y])[(NP, NI)]
    assert alone.busy == 360
    assert _tv(both) == _tv(alone)
    t: dict = {}
    cr.collect([x, y], NI, timing=cr.TimeRules(), times=t)   # a filter: subagent reads deferred (#1084)
    assert _tv(t[(NP, NI)]) == _tv(alone)


def test_time_workflow_agent_charged_through_run_id(tmp_path):
    d = tmp_path / "d"
    _workflow_session(d, gz=False, stamp=True)
    t = _times([d])
    # Main 180 (m1, m2, m3) + the agent's 60; the Workflow wait is linked, so not main busy.
    assert t[("alpha", "Issue-4")].busy == 240
    assert t[(NP, NI)].busy == 60                     # the dispatch wait, before the pair is set
    d2 = tmp_path / "d2"
    _workflow_session(d2, gz=False, run_id="wf_00000000-000", stamp=True)
    t = _times([d2])
    # Unmatched: the agent's 60 falls to (no project)/(no issue); the unlinked wait is main busy.
    assert t[("alpha", "Issue-4")].busy == 240
    assert t[(NP, NI)].busy == 120


def test_time_bad_or_backward_timestamp(tmp_path):
    acc = _timed(tmp_path, [
        _at(_call("c1", None), 0),
        {**_call("c2", None), "timestamp": "garbage", "uuid": str(uuid.UUID(int=10**9))},
        {**_call("c3", None), "timestamp": "2026-10-01T00:02:00.000", "uuid": str(uuid.UUID(int=10**9 + 1))},
        _at(_call("c4", None), 3),
    ], name="a")
    assert acc.busy == 180
    acc = _timed(tmp_path, [_at(_call("c1", None), 10), _at(_call("c2", None), 8)], name="b")
    assert (acc.busy, acc.wall()) == (0, 0)


ZERO_TIME = "time: agent wall 0.00h, agent busy 0.00h, operator 0.00h (0 operator events, 0 returns after absence, 0 by fallback)"


@pytest.mark.parametrize("records", [
    [_at(_call("c1", _usage(inp=1)), 0)],
    [_at(_call("c1", _usage(inp=1)), 0), _at(_call("c2", _usage(inp=1)), 10)],
], ids=["one-record", "over-cap"])
def test_time_extremes(tmp_path, records):
    d = _one(tmp_path, records)
    assert _tv(_times([d])[(NP, NI)]) == (0, 0, 0, 0, 0, 0)
    run = _cli("--transcripts", d, "--summary", "--time")
    assert run.returncode == 0, run.stderr
    assert _lines(run.stdout)[2] == f"(no project)/(no issue) {ZERO_TIME}"


def test_time_unlinked_background_wait_is_busy(tmp_path):
    acc = _timed(tmp_path, [_at(_end("e1"), 0), _at(_notify("bg1"), 40)], name="a")
    assert acc.busy == 2400
    d = _one(tmp_path, [
        _at(_agent("c1", "a1"), 0), _at(_result("a1", "launched in the background"), 1),
        _at(_end("e1"), 2), _at(_notify("a1"), 42),
    ], name="b")
    _subagent(d / "s.jsonl", "agent-a", "a1", [_at(_str("go"), 0), _at(_end("s1"), 1)])
    # The agent's 60 plus main's idle 1-2; the 40-min notification wait names a read agent: 0 from main.
    assert _times([d])[(NP, NI)].busy == 120


def test_time_wait_on_nested_agent_counts_for_the_parent_pair(tmp_path):
    d = _one(tmp_path, [
        *(_at(r, m) for r, m in zip(_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"), (0, 1))),
        _at(_agent("c1", "a1"), 2), _at(_result("a1", "done"), 32),
    ])
    _subagent(d / "s.jsonl", "agent-a", "a1", [
        _at(_str("go"), 2), _at(_agent("s1", "a2"), 3), _at(_result("a2", "done"), 31), _at(_end("s2"), 32),
    ])
    _subagent(d / "s.jsonl", "agent-n", "a2",
              [_at(_str("go"), 3)] + [_at(_call(f"n{m}", None), m) for m in (7, 11, 15, 19, 23, 27, 31)])
    t = _times([d])
    # alpha: main 1-2 (60) + a1's 2-3 and 31-32 (120) + a2's own 3-31 (1680). a1's wait on a2 would give the same
    # 1860; test_nested_agent_charged_to_its_launchers_pair_and_step tells the two apart.
    assert (t[("alpha", "Issue-4")].busy, t[("alpha", "Issue-4")].wall()) == (1860, 1860)
    # Only the dispatch wait 0-1 has no pair.
    assert t[(NP, NI)].busy == 60


def test_time_command_after_local_caveat_counts_latency(tmp_path):
    acc = _timed(tmp_path, [
        _at(_end("e1"), 0),
        _at(_str("<local-command-caveat>Caveat: generated locally</local-command-caveat>"), 1 / 60),
        _at(_typed("draft", "Issue-4"), 3),
    ])
    assert (acc.operator, acc.events, acc.returns) == (180, 1, 0)


def _peak(fn):
    tracemalloc.start()
    try:
        result = fn()
        return result, tracemalloc.get_traced_memory()[1]
    finally:
        tracemalloc.stop()


def test_time_memory_small_records(tmp_path):
    mb = int(os.environ.get("DEVAGENT_COST_REPORT_MEMORY_MB", "32"))
    d = tmp_path / "small"
    d.mkdir()
    path = d / "small.jsonl"
    try:
        blocks = _big_session(path, mb, filler="x" * 2048, stamp=True)
        records = 2 * blocks + 2
        _, base = _peak(lambda: cr.collect([d], None))
        times = {}
        _, peak = _peak(lambda: cr.collect([d], None, timing=cr.TimeRules(), times=times))
        print(f"memory: {records} records, peak {base} without --time, {peak} with")
        assert peak <= 2 * base + 16 * records + 8 * 2**20
        assert times[("alpha", "Issue-4")].busy > 0
    finally:
        path.unlink(missing_ok=True)


def test_time_memory_does_not_grow_with_transcript_size(tmp_path):
    mb = int(os.environ.get("DEVAGENT_COST_REPORT_MEMORY_MB", "32"))
    d = tmp_path / "big"
    d.mkdir()
    path = d / "big.jsonl"
    try:
        _big_session(path, mb, stamp=True)
        size = path.stat().st_size
        times = {}
        _, peak = _peak(lambda: cr.collect([d], None, timing=cr.TimeRules(), times=times))
        print(f"memory: {size} bytes, peak {peak} bytes with --time")
        assert peak < 200 * 2**20
        assert peak < size / 4
        assert times[("alpha", "Issue-4")].busy > 0     # the time path ran (pothole L190)
    finally:
        path.unlink(missing_ok=True)


# Task 5: CLI.

RULE_LINE = "time rule: idle_gap 5m, tool_gap 60m, attention_cap 15m"
ALPHA_COST, BETA_COST = GOLDEN_SUMMARY.splitlines()
ALPHA_TIME = ("alpha/Issue-4 time: agent wall 0.20h, agent busy 0.20h, operator 0.17h "
              "(4 operator events, 0 returns after absence, 1 by fallback)")
BETA_TIME = ("beta/Issue-5 time: agent wall 0.03h, agent busy 0.03h, operator 0.00h "
             "(1 operator events, 1 returns after absence, 0 by fallback)")


def test_cli_time_line_follows_each_cost_line(tmp_path):
    d = _time_fixture(tmp_path / "timefix")
    run = _cli("--transcripts", d, "--time")
    assert run.returncode == 0, run.stderr
    out = run.stdout.splitlines()
    assert out[2] == RULE_LINE
    for cost, time in ((ALPHA_COST, ALPHA_TIME), (BETA_COST, BETA_TIME)):
        assert out[out.index(cost) + 1] == time


def test_cli_time_summary_lines(tmp_path):
    d = _time_fixture(tmp_path / "timefix")
    run = _cli("--transcripts", d, "--summary", "--time")
    assert run.returncode == 0, run.stderr
    assert _strip_1167_text(run.stdout).splitlines() == [RULE_LINE, ALPHA_COST, ALPHA_TIME, BETA_COST, BETA_TIME]


def test_cli_time_project_issue_prints_side_pair(tmp_path):
    d = _time_fixture(tmp_path / "timefix")
    _draft_session(d)
    run = _cli("--transcripts", d, "--project", "alpha", "--issue", "4", "--summary", "--time")
    assert run.returncode == 0, run.stderr
    kinds = [ln.split(":")[0] for ln in run.stdout.splitlines() if " busy by kind: " in ln]
    assert kinds == ["alpha/Issue-4 busy by kind", "(no project)/Issue-4 busy by kind"]   # #1167
    out = _strip_1167_text(run.stdout).splitlines()
    assert len(out) == 5
    assert out[0] == RULE_LINE
    assert out[1] == ALPHA_COST and out[2] == ALPHA_TIME
    assert out[3].startswith("(no project)/Issue-4: ")
    assert out[4] == f"(no project)/Issue-4 {ZERO_TIME}"


@pytest.mark.parametrize("flag", ["--idle-gap", "--tool-gap", "--attention-cap"])
def test_cli_time_param_flags(tmp_path, flag):
    d = _time_fixture(tmp_path / "timefix")
    run = _cli("--transcripts", d, "--summary", "--time", "--idle-gap", "2")
    assert run.returncode == 0, run.stderr
    out = run.stdout.splitlines()
    assert out[0] == "time rule: idle_gap 2m, tool_gap 60m, attention_cap 15m"
    assert out[2].startswith("alpha/Issue-4 time: agent wall 0.15h, agent busy 0.15h, ")
    run = _cli("--transcripts", d, "--summary", "--time", "--tool-gap", "0.5")
    assert run.returncode == 0, run.stderr
    assert run.stdout.splitlines()[0] == "time rule: idle_gap 5m, tool_gap 0.5m, attention_cap 15m"
    for bad in ("0", "-1", "nan", "inf", "abc"):
        run = _cli("--transcripts", d, "--summary", "--time", flag, bad)
        assert run.returncode == 2, (flag, bad, run.stdout)
        assert run.stdout == ""
    run = _cli("--transcripts", d, "--summary", flag, "5")
    assert run.returncode == 2
    assert f"{flag} needs --time" in run.stderr


TIME_KEYS = {"agent_wall_s", "agent_busy_s", "operator_s", "operator_events", "returns_after_absence", "fallback_events"}
STEP_KEYS = {"agent_busy_s", "busy_by_kind_s", "calls", "main", "subagents", "total"}   # #1167


def test_cli_time_json(tmp_path):
    d = _time_fixture(tmp_path / "timefix")
    run = _cli("--transcripts", d, "--json", "--time")
    assert run.returncode == 0, run.stderr
    lines = _lines(run.stdout)
    objs = [json.loads(ln) for ln in lines]
    assert [(o["project"], o["issue"]) for o in objs] == [("alpha", "Issue-4"), ("beta", "Issue-5")]
    rule = '"time_rule": {"attention_cap_s": 900.0, "idle_gap_s": 300.0, "tool_gap_s": 3600.0}'
    for ln, o in zip(lines, objs):
        assert set(o) == JSON_KEYS | TIME_KEYS | {"time_rule", "busy_by_kind_s", "steps"}
        assert rule in ln
        kinds = [o["busy_by_kind_s"]] + [st["busy_by_kind_s"] for st in o["steps"].values()]
        assert o["steps"] and all(set(k) == {"main", "subagents"} for k in kinds)
        assert all(set(k[w]) == set(cr.KINDS) for k in kinds for w in ("main", "subagents"))
        assert all(set(st) == STEP_KEYS for st in o["steps"].values())
    assert {k: objs[0][k] for k in TIME_KEYS} == {
        "agent_wall_s": 720.0, "agent_busy_s": 720.0, "operator_s": 600.0,
        "operator_events": 4, "returns_after_absence": 0, "fallback_events": 1}
    assert {k: objs[1][k] for k in TIME_KEYS} == {
        "agent_wall_s": 120.0, "agent_busy_s": 120.0, "operator_s": 0.0,
        "operator_events": 1, "returns_after_absence": 1, "fallback_events": 0}
    assert _cli("--transcripts", d, "--json", "--time").stdout == run.stdout   # byte-identical reruns
    two = _cli("--transcripts", d, "--json", "--time", "--idle-gap", "2")
    assert all('"idle_gap_s": 120.0' in ln for ln in _lines(two.stdout))


def test_cli_time_archive(tmp_path):
    store = tmp_path / "store"
    _time_fixture(store / "h1" / "timefix", gz=True)
    live = _time_fixture(tmp_path / "timefix")
    arc = _cli("--archive", store, "--time", "--summary")
    liv = _cli("--transcripts", live, "--time", "--summary")
    assert arc.returncode == 0 and liv.returncode == 0, (arc.stderr, liv.stderr)
    assert arc.stdout == liv.stdout
    assert ALPHA_TIME in arc.stdout.splitlines()


# --- Issue-732: overhead ------------------------------------------------------

def _config_dirs(projects):
    """Write DA_HOME/config.toml: one [project.<name>] table per entry, with the given dir keys."""
    body = ""
    for name, keys in projects.items():
        body += f"[project.{name}]\n"
        for k, v in keys.items():
            body += f"{k} = {json.dumps(v)}\n"
        body += "\n"
    Path(os.environ["DA_HOME"], "config.toml").write_text(body, encoding="utf-8")


def _in(rec, cwd):
    return {**rec, "cwd": cwd}


def _bash_hint(mid, tid, command, usage):
    """An assistant Bash call that has usage (one record: the tool_use is in its message's first record)."""
    return _call(mid, usage, _tool(tid, "Bash", command=command))


OVH_CONFIG = {
    "alpha": {"source_dir": "/work/alpha", "devdoc_dir": "/work/devdoc/alpha"},
    "beta": {"source_dir": "/work/beta", "devdoc_dir": "/work/devdoc/beta", "worktree_root": "/work/trees/beta"},
}


def _overhead_fixture(tmp_path):
    """Sessions H, W, B, N, M exercising every overhead path; each call's inp is a distinct power of two."""
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "ovh"
    inp = (2 ** i for i in itertools.count())

    def c(mid, *tools):
        return _call(mid, _usage(inp=next(inp)), *tools)

    dd = "/work/devdoc"
    h = [
        c("h1"),
        _typed("reap", "alpha"),
        c("h2"),
        c("h3", _tool("a1", "Agent", description="x")),
        _typed("reap", "beta"),
        c("h4"),
        _bash_hint("h5", "b1", "DEVAGENT_PROJECT=gamma x", _usage(inp=next(inp))),
        *_dispatch("n1", "alpha", "Issue-4", 2, "draft", "h6"),
        c("h7"),
        _typed("reap", "beta"),
        c("h8"),
        _bash_hint("h9", "n2", 'DEVAGENT_PROJECT=beta bash "x/scripts/next.sh" beta --auto', _usage(inp=next(inp))),
        _result("n2", "dispatch: beta/Issue-9 — step 2 (draft), skill-backed"),
        c("h10"),
        c("h11"),
    ]
    _write(d / "H.jsonl", [_in(r, dd) for r in h], mtime=1000)
    _subagent(d / "H.jsonl", "agent-a1", "a1", [_in(_call("s1", _usage(inp=next(inp))), dd)])
    w = [_in(c("w1"), "/work/alpha-wt/issue-9"), _in(c("w2"), "/work/alpha-wt/issue-9"), _in(c("w3"), "/home/op")]
    _write(d / "W.jsonl", w, mtime=2000)
    _subagent(d / "W.jsonl", "agent-zz", "zz", [_in(_call("s2", _usage(inp=next(inp))), "/work/beta/x")])
    b = [
        _bash_hint("b1", "x1", "export DEVAGENT_PROJECT=beta", _usage(inp=next(inp))),
        c("b2"),
        _bash_hint("b3", "x2", 'export DEVAGENT_PROJECT="${DEVAGENT_PROJECT:?name}"', _usage(inp=next(inp))),
        c("b4"),
    ]
    _write(d / "B.jsonl", [_in(r, dd) for r in b], mtime=3000)
    _write(d / "N.jsonl", [_in(c("n1c"), dd)], mtime=4000)
    _write(d / "M.jsonl", [c("m1")], mtime=5000)
    return d


# Captured at HEAD 978ca39 (before any cost-report.py change) by
# analysis/2026-11-13-t1-overhead-golden-run.txt; never from new code.
GOLDEN_OVH_FULL = (
    'Token cost by step, from <DIR>\n'
    'input-token equivalents, weighted by price vs base input: cache read 0.1, cache write 1.25 (5m) / 2 (1h), output 5\n'
    '\n'
    '(no project)/(no issue): 2.1M input-token equivalents over 5 session(s), 14 calls, peak context 1048K (main 2.1M, subagents 0.0M)\n'
    '  step                   calls  peak ctx   main M   sub M  total M  share\n'
    '  (no step)                 10     1048K     2.08    0.02     2.10   100%\n'
    '  reap                       4        0K     0.00    0.00     0.00     0%\n'
    '\n'
    'alpha/Issue-4: 0.0M input-token equivalents over 1 session(s), 3 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
    '  step                   calls  peak ctx   main M   sub M  total M  share\n'
    '  draft                      1        0K     0.00    0.00     0.00    14%\n'
    '  reap                       2        0K     0.00    0.00     0.00    86%\n'
    '\n'
    'beta/Issue-9: 0.0M input-token equivalents over 1 session(s), 2 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
    '  step                   calls  peak ctx   main M   sub M  total M  share\n'
    '  draft                      2        0K     0.00    0.00     0.00   100%\n'
)
GOLDEN_OVH_SUMMARY = (
    '(no project)/(no issue): 2.1M input-token equivalents over 5 session(s), 14 calls, peak context 1048K (main 2.1M, subagents 0.0M)\n'
    'alpha/Issue-4: 0.0M input-token equivalents over 1 session(s), 3 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
    'beta/Issue-9: 0.0M input-token equivalents over 1 session(s), 2 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
)
GOLDEN_OVH_JSON = (
    '{"calls": 14, "issue": "(no issue)", "main": 2078751.0, "peak_context": 1048576, "project": "(no project)", "sessions": 5, "sources": [{"cwd_slug": "ovh", "host": "local", "session": "B"}, {"cwd_slug": "ovh", "host": "local", "session": "H"}, {"cwd_slug": "ovh", "host": "local", "session": "M"}, {"cwd_slug": "ovh", "host": "local", "session": "N"}, {"cwd_slug": "ovh", "host": "local", "session": "W"}], "subagents": 17408.0, "total": 2096159.0}\n'
    '{"calls": 3, "issue": "Issue-4", "main": 224.0, "peak_context": 128, "project": "alpha", "sessions": 1, "sources": [{"cwd_slug": "ovh", "host": "local", "session": "H"}], "subagents": 0.0, "total": 224.0}\n'
    '{"calls": 2, "issue": "Issue-9", "main": 768.0, "peak_context": 512, "project": "beta", "sessions": 1, "sources": [{"cwd_slug": "ovh", "host": "local", "session": "H"}], "subagents": 0.0, "total": 768.0}\n'
)
GOLDEN_OVH_TIME_SUMMARY = (
    'time rule: idle_gap 5m, tool_gap 60m, attention_cap 15m\n'
    '(no project)/(no issue): 2.1M input-token equivalents over 5 session(s), 14 calls, peak context 1048K (main 2.1M, subagents 0.0M)\n'
    '(no project)/(no issue) time: agent wall 0.00h, agent busy 0.00h, operator 0.00h (0 operator events, 0 returns after absence, 0 by fallback)\n'
    'alpha/Issue-4: 0.0M input-token equivalents over 1 session(s), 3 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
    'alpha/Issue-4 time: agent wall 0.00h, agent busy 0.00h, operator 0.00h (0 operator events, 0 returns after absence, 0 by fallback)\n'
    'beta/Issue-9: 0.0M input-token equivalents over 1 session(s), 2 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
    'beta/Issue-9 time: agent wall 0.00h, agent busy 0.00h, operator 0.00h (0 operator events, 0 returns after absence, 0 by fallback)\n'
)


def test_cli_output_without_overhead_is_unchanged(tmp_path):
    d = _overhead_fixture(tmp_path)
    runs = [_cli("--transcripts", d, *f) for f in ((), ("--summary",), ("--json",), ("--summary", "--time"))]
    assert [r.returncode for r in runs] == [0, 0, 0, 0], [r.stderr for r in runs]
    assert runs[0].stdout.replace(str(d), "<DIR>") == GOLDEN_OVH_FULL
    assert runs[1].stdout == GOLDEN_OVH_SUMMARY
    assert _without_raw(runs[2].stdout) == GOLDEN_OVH_JSON
    assert _strip_1167_text(runs[3].stdout) == GOLDEN_OVH_TIME_SUMMARY


def test_project_dirs_reads_source_devdoc_and_worktree_root():
    _config_dirs({
        "alpha": {"source_dir": "/work/alpha", "devdoc_dir": "/work/devdoc/alpha"},
        "beta": {"source_dir": "/work/beta", "devdoc_dir": "/work/devdoc/beta", "worktree_root": "/work/trees/beta"},
        "gamma": {"source_dir": "~/g"},
        "delta": {"source_dir": 7},
        "epsilon": {"source_dir": "/work/eps", "worktree_root": "/work/eps-wt"},
    })
    lst = cr.project_dirs(cr._project_tables())
    g = os.path.expanduser("~/g")
    assert set(lst) == {
        ("/work/alpha", "alpha"), ("/work/alpha-wt", "alpha"), ("/work/devdoc/alpha", "alpha"),
        ("/work/beta", "beta"), ("/work/trees/beta", "beta"), ("/work/devdoc/beta", "beta"),
        (g, "gamma"), (g + "-wt", "gamma"),
        ("/work/eps", "epsilon"), ("/work/eps-wt", "epsilon"),
    }
    assert len(lst) == len(set(lst))


@pytest.mark.parametrize("path, expected", [
    ("/work/a/", "/work/a"), ("/", "/"), ("/Work/A", "/Work/A"),
    ("C:\\Programs\\src\\devDoc\\", "c:/Programs/src/devDoc"),
    ("/c/Programs", "c:/Programs"), ("/C/x", "c:/x"),
    ("/c", "c:/"), ("/c/", "c:/"), ("c:", "c:/"), ("c:/", "c:/"), ("C:\\", "c:/"),
])
def test_norm_paths(path, expected):
    assert cr._norm(path) == expected


@pytest.mark.parametrize("r", ["c:/x/proj", "C:/x/proj", "c:/x/proj/"])
@pytest.mark.parametrize("p, under", [
    ("C:\\x\\proj", True), ("c:\\x\\proj", True), ("/c/x/proj", True), ("/C/x/proj", True),
    ("C:/x/proj/sub/", True), ("c:\\x\\proj\\sub", True),
    ("c:/x/proj2", False), ("/d/x/proj", False), ("c:/x/Proj", False),
])
def test_under_spec_spellings(p, r, under):
    assert cr._under(p, r) is under


def test_under_roots_and_empty():
    assert cr._under("c:/x/proj", "c:/") is True
    assert cr._under("c:/x/proj", "/c") is True
    assert cr._under("/anything", "/") is True
    assert cr._under("", "/work") is False
    assert cr._under("/work", "") is False


def test_under_identity_first(tmp_path):
    real = tmp_path / "real"
    (real / "sub").mkdir(parents=True)
    (tmp_path / "realx").mkdir()
    (tmp_path / "link").symlink_to(real)
    assert cr._under(str(tmp_path / "link" / "sub"), str(real)) is True   # identity: the string rule says no
    assert cr._under(str(tmp_path / "realx"), str(real)) is False


DIR_CONFIG = {
    "alpha": {"source_dir": "/work/alpha"},
    "beta": {"source_dir": "/work/alpha/vendor/beta"},
    "gamma": {"source_dir": "/work/same"},
    "delta": {"source_dir": "/work/same"},
    "epsilon": {"source_dir": "/work/eps", "devdoc_dir": "/work/eps"},
    "win": {"source_dir": "C:/Work/Alpha"},
}


@pytest.mark.parametrize("cwd, project", [
    ("/work/alpha", "alpha"),
    ("/work/alpha/src", "alpha"),
    ("/work/alpha/vendor/beta/x", "beta"),
    ("/work/alphabet", None),
    ("/work", None),
    ("/work/same/x", None),
    ("/work/eps/x", "epsilon"),
    ("c:\\Work\\Alpha\\x", "win"),
    ("c:\\work\\alpha\\x", None),
])
def test_dir_project_longest_match_and_boundaries(cwd, project):
    _config_dirs(DIR_CONFIG)
    dirs = cr.project_dirs(cr._project_tables())
    cache = {}
    assert cr._dir_project(cwd, dirs, cache) == project
    assert cr._dir_project(cwd, dirs, cache) == project   # cached answer agrees


@pytest.mark.parametrize("cmd, values", [
    ("DEVAGENT_PROJECT=beta bash x", ("beta",)),
    ("export DEVAGENT_PROJECT=beta", ("beta",)),
    ('export DEVAGENT_PROJECT="beta"; y', ("beta",)),
    ("DEVAGENT_PROJECT='beta' z", ("beta",)),
    ("(DEVAGENT_PROJECT=factor-ai bash s)", ("factor-ai",)),
    ("DEVAGENT_PROJECT=alpha a; DEVAGENT_PROJECT=beta b", ("alpha", "beta")),
    ('export DEVAGENT_PROJECT="${DEVAGENT_PROJECT:?name}"', ()),
    ('if DEVAGENT_PROJECT="$project"', ()),
    ("DEVAGENT_PROJECT=$P x", ()),
    ("MY_DEVAGENT_PROJECT=beta x", ()),
    ("DEVAGENT_PROJECT=beta$x y", ()),
    ("echo $DEVAGENT_PROJECT", ()),
    ("DEVAGENT_PROJECT=", ()),
])
def test_project_assign_shapes(cmd, values):
    assert cr._assigned_projects(cmd) == values


@pytest.mark.parametrize("name, args, hint", [
    ("reap", "alpha", "alpha"),
    ("catchup", "beta", "beta"),
    ("next", "alpha --auto", "alpha"),
    ("next", "alpha 7 --auto", "alpha"),
    ("history", "--project beta", "beta"),
    ("reap", "alpha Issue-4", None),
    ("next", "alpha Issue-8 --auto", "alpha"),  # a driver never moves the pair, so it still hints (#884)
    ("pull", "alpha origin 7", None),
    ("pull", "alpha", None),
    ("wbs", "update alpha", "alpha"),
    ("wbs", "init alpha", "alpha"),
    ("auth", "status alpha", "alpha"),
    ("capture", "alpha beta notes", "alpha"),
    ("wbs", "update alpha Issue-3", None),
    ("reap", "gamma", None),
    ("resume", "alpha 7", None),              # a bare number in the issue slot names the issue (#1053)
    ("reap", "--project=beta", "beta"),
    ("where", "", None),
    ("reap", "alpha Issue-Fork-3", None),     # a fork id names the issue too (#891)
    ("next", "alpha Issue-Fork-3 --auto", "alpha"),  # as Issue-8 above: a driver still hints (#884)
])
def test_typed_hint_shapes(name, args, hint):
    assert cr._typed_hint(name, tuple(args.split()), {"alpha", "beta"}) == hint


def test_scan_dispatch_and_hint_in_one_command():
    recs = [
        _bash_hint("m1", "n1", 'DEVAGENT_PROJECT=beta bash "x/scripts/next.sh" beta --auto', _usage(inp=1)),
        _result("n1", "dispatch: beta/Issue-9 — step 2 (draft), skill-backed"),
        _call("m2", _usage(inp=2)),
    ]
    tape = cr.scan(recs, set())
    assert ("hint", ("beta",)) in tape.events
    assert any(e[0] == "dispatch" and e[1:3] == ("beta", "Issue-9") for e in tape.events)
    buckets, _, _, _ = cr.replay(tape, {"beta"})
    assert [(pair, b.calls) for pair, _, b, _ in buckets] == [((NP, NI), 1), (("beta", "Issue-9"), 1)]


def test_scan_buckets_split_on_cwd_and_replay_tags_hint():
    recs = [
        _in(_call("m1", _usage(inp=1)), "/a"),
        _in(_call("m2", _usage(inp=2)), "/a"),
        _in(_call("m3", _usage(inp=4)), "/b"),
        _typed("reap", "alpha"),
        _in(_call("m4", _usage(inp=8), _tool("t1", "Agent", description="x")), "/b"),
        _call("m5", _usage(inp=16)),
    ]
    tape = cr.scan(recs, set())
    buckets, launches, _, places = cr.replay(tape, {"alpha"})
    assert [(b.calls, tag) for _, _, b, tag in buckets] == [
        (2, (None, "/a")), (1, (None, "/b")), (1, ("alpha", "/b")), (1, ("alpha", None))]
    assert places == {"t1": ("alpha", "/b")}
    assert launches == {"t1": ((NP, NI), "reap")}


def _ov(ov):
    """{label: (calls, main + sub, (hint, cwd, unassigned))} for an overhead dict filled by collect."""
    out = {}
    for (kind, name), o in ov.items():
        label = f"{name}/(overhead)" if kind == "project" else f"(unassigned) {name}"
        steps = o.steps.values()
        out[label] = (sum(r.calls for r in steps), sum(r.main + r.sub for r in steps),
                      (o.rules["hint"], o.rules["cwd"], o.rules["unassigned"]))
    return out


def _collect_ov(*dirs):
    ov = {}
    rows, sessions = cr.collect(list(dirs), None, overhead=ov)
    return rows, sessions, ov


EW = "/work/elsewhere"


def _c(mid, inp, *tools, cwd=EW):
    return _in(_call(mid, _usage(inp=inp), *tools), cwd)


def test_overhead_typed_hint_places_following_calls(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", [_c("c1", 1), _typed("reap", "alpha"), _c("c2", 2), _c("c3", 4)])
    rows, _, ov = _collect_ov(d)
    assert _ov(ov) == {"alpha/(overhead)": (2, 6.0, (2, 0, 0)), f"(unassigned) {EW}": (1, 1.0, (0, 0, 1))}
    assert rows[(NP, NI)]["reap"].calls == 2


def _bash_session(project):
    return [
        _c("c1", 1),
        _in(_bash_hint("c2", "t2", f"DEVAGENT_PROJECT={project} x", _usage(inp=2)), EW),
        _c("c3", 4),
        _in(_bash_hint("c4", "t4", "DEVAGENT_PROJECT=gamma y", _usage(inp=8)), EW),
        _c("c5", 16),
        _in(_bash_hint("c6", "t6", 'export DEVAGENT_PROJECT="${DEVAGENT_PROJECT:?n}"', _usage(inp=32)), EW),
        _c("c7", 64),
    ]


def test_overhead_bash_hint_and_ignored_values(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", _bash_session("beta"))
    assert _ov(_collect_ov(d)[2]) == {"beta/(overhead)": (6, 126.0, (6, 0, 0)), f"(unassigned) {EW}": (1, 1.0, (0, 0, 1))}
    g = tmp_path / "g"
    _write(g / "G.jsonl", _bash_session("gamma"))
    assert _ov(_collect_ov(g)[2]) == {f"(unassigned) {EW}": (7, 127.0, (0, 0, 7))}


def test_overhead_bash_hint_in_a_later_record_of_its_message(tmp_path):
    """A message split over two records is counted at the first: the hint lands after its own call (improve B1)."""
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", [
        _c("c1", 1),
        _c("m2", 2),
        _in(_bash_hint("m2", "t2", "DEVAGENT_PROJECT=beta x", _usage(inp=2)), EW),
        _c("c3", 4),
    ])
    assert _ov(_collect_ov(d)[2]) == {f"(unassigned) {EW}": (2, 3.0, (0, 0, 2)), "beta/(overhead)": (1, 4.0, (1, 0, 0))}


def test_overhead_two_hints_split_at_the_second(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", [_typed("reap", "alpha"), _c("c1", 1), _c("c2", 2), _typed("reap", "beta"), _c("c3", 4)])
    assert _ov(_collect_ov(d)[2]) == {"alpha/(overhead)": (2, 3.0, (2, 0, 0)), "beta/(overhead)": (1, 4.0, (1, 0, 0))}


def test_overhead_cwd_rule_worktree_root_and_devdoc_parent(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "X.jsonl", [_c("x1", 1, cwd="/work/alpha-wt/issue-9"), _c("x2", 2, cwd="/work/alpha-wt/issue-9")], mtime=1)
    _write(d / "Y.jsonl", [_c("y1", 4, cwd="/work/devdoc")], mtime=2)
    assert _ov(_collect_ov(d)[2]) == {"alpha/(overhead)": (2, 3.0, (0, 2, 0)), "(unassigned) /work/devdoc": (1, 4.0, (0, 0, 1))}


def test_overhead_hint_never_changes_the_pair(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", [*_dispatch("n1", "alpha", "Issue-4", 2, "draft", "d0"),
                           _c("c1", 1), _typed("reap", "beta"), _c("c2", 2)])
    rows, _, ov = _collect_ov(d)
    assert set(rows) == {("alpha", "Issue-4")} and _calls(rows, ("alpha", "Issue-4")) == 2
    assert ov == {}
    p = tmp_path / "p"   # positive control: without the dispatch the hint places c2 on beta
    _write(p / "S.jsonl", [_c("c1", 1), _typed("reap", "beta"), _c("c2", 2)])
    assert _ov(_collect_ov(p)[2])["beta/(overhead)"] == (1, 2.0, (1, 0, 0))


def test_overhead_hint_not_carried_across_sessions(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S1.jsonl", [_typed("reap", "alpha"), _c("c1", 1)], mtime=1)
    _write(d / "S2.jsonl", [_c("c2", 2)], mtime=2)
    assert _ov(_collect_ov(d)[2]) == {"alpha/(overhead)": (1, 1.0, (1, 0, 0)), f"(unassigned) {EW}": (1, 2.0, (0, 0, 1))}


def test_overhead_subagent_follows_its_launch(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", [_typed("reap", "alpha"), _c("c1", 1, _tool("a1", "Agent", description="x"))])
    _subagent(d / "S.jsonl", "agent-a1", "a1", [_in(_call("s1", _usage(out=10)), "/work/beta")])
    _subagent(d / "S.jsonl", "agent-zz", "zz", [_in(_call("s2", _usage(out=10)), "/work/beta/x")])
    ov = _collect_ov(d)[2]
    alpha, beta = ov[("project", "alpha")], ov[("project", "beta")]
    assert sum(r.sub for r in alpha.steps.values()) == 50 and sum(r.calls for r in alpha.steps.values()) == 1
    assert sum(r.sub for r in beta.steps.values()) == 50 and sum(r.calls for r in beta.steps.values()) == 0
    assert beta.rules == {"hint": 0, "cwd": 0, "unassigned": 0}


def test_overhead_cwd_change_inside_a_bucket(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", [_c("c1", 1, cwd="/work/alpha"), _c("c2", 2, cwd="/work/alpha"), _c("c3", 4, cwd="/home/op")])
    assert _ov(_collect_ov(d)[2]) == {"alpha/(overhead)": (2, 3.0, (0, 2, 0)), "(unassigned) /home/op": (1, 4.0, (0, 0, 1))}


def test_overhead_missing_cwd_is_no_cwd(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", [_call("c1", _usage(inp=1))])
    assert _ov(_collect_ov(d)[2]) == {"(unassigned) (no cwd)": (1, 1.0, (0, 0, 1))}


def test_overhead_windows_cwd_through_collect(tmp_path):
    """Drive-letter cwds through scan, replay and placement, on any host (improve B9; spec 8.1 fallback)."""
    _config_dirs({"alpha": {"source_dir": "C:/Work/Alpha"}})
    d = tmp_path / "s"
    _write(d / "S1.jsonl", [_c("c1", 1, cwd="C:\\Work\\Alpha\\x"), _c("c2", 2, cwd="C:\\Work\\Alpha\\x")], mtime=1)
    _write(d / "S2.jsonl", [_c("c3", 4, cwd="c:\\work\\alpha\\x")], mtime=2)
    assert _ov(_collect_ov(d)[2]) == {"alpha/(overhead)": (2, 3.0, (0, 2, 0)), "(unassigned) c:/work/alpha/x": (1, 4.0, (0, 0, 1))}


def _ovh_with_copies(tmp_path):
    d = _overhead_fixture(tmp_path)
    d2 = tmp_path / "ovh2"
    d2.mkdir()
    (d2 / "H.jsonl").write_bytes((d / "H.jsonl").read_bytes())
    with gzip.open(d2 / "B.jsonl.gz", "wb") as f:
        f.write((d / "B.jsonl").read_bytes())
    return [d, d2]


def test_overhead_sum_equals_no_project_no_issue(tmp_path):
    rows, sessions, ov = _collect_ov(*_ovh_with_copies(tmp_path))
    steps = [r for o in ov.values() for r in o.steps.values()]
    np_ni = rows[(NP, NI)].values()
    assert sum(r.calls for r in steps) == _calls(rows, (NP, NI))
    assert sum(r.main for r in steps) == pytest.approx(sum(r.main for r in np_ni))
    assert sum(r.sub for r in steps) == pytest.approx(sum(r.sub for r in np_ni))
    assert set().union(*(o.sessions for o in ov.values())) <= sessions[(NP, NI)]
    for o in ov.values():
        assert sum(o.rules.values()) == sum(r.calls for r in o.steps.values())


def test_overhead_does_not_change_rows(tmp_path):
    dirs = _ovh_with_copies(tmp_path)
    rows_a, sessions_a = cr.collect(dirs, None)
    rows_b, sessions_b = cr.collect(dirs, None, overhead={})
    assert _rows_equal(rows_a, rows_b) and sessions_a == sessions_b


# Hand-computed from _overhead_fixture's inputs (each call's inp is a distinct power of two).
OVH_SUMMARY = [
    "alpha/(overhead): 0.0M input-token equivalents over 2 session(s), 4 calls, peak context 4K "
    "(main 0.0M, subagents 0.0M); hint 2, cwd 2",
    "beta/(overhead): 0.5M input-token equivalents over 3 session(s), 6 calls, peak context 262K "
    "(main 0.5M, subagents 0.0M); hint 6, cwd 0",
    "(unassigned) (no cwd): 1.0M input-token equivalents over 1 session(s), 1 calls, peak context 1048K "
    "(main 1.0M, subagents 0.0M)",
    "(unassigned) /home/op: 0.0M input-token equivalents over 1 session(s), 1 calls, peak context 8K "
    "(main 0.0M, subagents 0.0M)",
    "(unassigned) /work/devdoc: 0.5M input-token equivalents over 2 session(s), 2 calls, peak context 524K "
    "(main 0.5M, subagents 0.0M)",
]
OVH_JSON_KEYS = {"calls", "cwd", "main", "peak_context", "project", "raw", "rules", "sessions", "sources", "subagents", "total"}


def _lbl(line):
    return line.split(": ", 1)[0]


def test_cli_overhead_summary_lines(tmp_path):
    d = _overhead_fixture(tmp_path)
    run = _cli("--transcripts", d, "--overhead", "--summary")
    assert run.returncode == 0, run.stderr
    got = run.stdout.splitlines()
    assert {_lbl(x): x for x in got} == {_lbl(x): x for x in OVH_SUMMARY}
    assert got == OVH_SUMMARY


def test_cli_overhead_full_table(tmp_path):
    d = _overhead_fixture(tmp_path)
    run = _cli("--transcripts", d, "--overhead")
    assert run.returncode == 0, run.stderr
    lines = run.stdout.splitlines()
    assert lines[0] == f"Token cost by step, from {d}" and lines[1].startswith("input-token equivalents, weighted")
    headings = [ln for ln in lines if ln and not ln.startswith(" ") and ln not in lines[:2]]
    assert headings == OVH_SUMMARY
    i = lines.index(OVH_SUMMARY[0])
    assert lines[i + 1].split() == ["step", "calls", "peak", "ctx", "main", "M", "sub", "M", "total", "M", "share"]
    assert any(ln.split()[0] == "reap" for ln in lines[i + 2:lines.index(OVH_SUMMARY[1])] if ln.strip())


def test_cli_overhead_project_filter(tmp_path):
    d = _overhead_fixture(tmp_path)
    run = _cli("--transcripts", d, "--project", "alpha", "--overhead", "--summary")
    assert run.returncode == 0 and run.stdout.splitlines() == [OVH_SUMMARY[0]]
    none = _cli("--transcripts", d, "--project", "nobody", "--overhead")
    assert none.returncode == 1 and none.stdout == ""
    assert "cost-report: no overhead calls placed on project nobody" in none.stderr.splitlines()


def test_cli_overhead_none_found(tmp_path):
    d = tmp_path / "s"
    _write(d / "S.jsonl", [*_dispatch("n1", "alpha", "Issue-4", 2, "draft", "d0"), _call("c1", _usage(inp=1))])
    run = _cli("--transcripts", d, "--overhead")
    assert (run.returncode, run.stdout) == (1, "")
    assert "cost-report: no overhead calls" in run.stderr.splitlines()


@pytest.mark.parametrize("extra, message", [
    (("--issue", "4"), "--overhead does not take --issue"),
    (("--time",), "--overhead does not take --time"),
    (("--idle-gap", "5"), "--idle-gap needs --time"),
])
def test_cli_overhead_flag_conflicts(tmp_path, extra, message):
    d = _overhead_fixture(tmp_path)
    run = _cli("--transcripts", d, "--overhead", *extra)
    assert (run.returncode, run.stdout) == (2, "")
    assert message in run.stderr


def test_cli_overhead_json_shape_and_sum(tmp_path):
    d = _overhead_fixture(tmp_path)
    run = _cli("--transcripts", d, "--overhead", "--json")
    assert run.returncode == 0, run.stderr
    objs = [json.loads(ln) for ln in run.stdout.splitlines()]
    assert [(o["project"], o["cwd"]) for o in objs] == [
        ("alpha", None), ("beta", None), ("(unassigned)", "(no cwd)"), ("(unassigned)", "/home/op"),
        ("(unassigned)", "/work/devdoc")]
    for o in objs:
        assert set(o) == OVH_JSON_KEYS
        assert set(o["rules"]) == {"cwd", "hint", "unassigned"} and sum(o["rules"].values()) == o["calls"]
    no_issue = next(json.loads(ln) for ln in _cli("--transcripts", d, "--json").stdout.splitlines()
                    if json.loads(ln)["project"] == NP)
    assert sum(o["calls"] for o in objs) == no_issue["calls"]
    assert sum(o["total"] for o in objs) == pytest.approx(no_issue["total"], abs=0.01 * len(objs))
    assert objs[0]["rules"] == {"cwd": 2, "hint": 2, "unassigned": 0}
    assert {s["session"] for s in objs[1]["sources"]} == {"B", "H", "W"}
    assert _cli("--transcripts", d, "--overhead", "--json").stdout == run.stdout


def test_cli_overhead_scans_every_dir(tmp_path):
    _config_dirs(OVH_CONFIG)
    root = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects"
    _write(root / _cwd_slug() / "S1.jsonl", [_typed("reap", "alpha"), _c("c1", 1)])
    _write(root / "Y" / "S2.jsonl", [_typed("reap", "alpha"), _c("c2", 2)])
    every = _cli("--overhead", "--summary")
    assert every.returncode == 0, every.stderr
    assert every.stdout.startswith("alpha/(overhead): 0.0M input-token equivalents over 2 session(s), 2 calls")
    one = _cli("--overhead", "--summary", "--transcripts", root / "Y")
    assert one.stdout.startswith("alpha/(overhead): 0.0M input-token equivalents over 1 session(s), 1 calls")


def test_cli_overhead_archive(tmp_path):
    _config_dirs(OVH_CONFIG)
    _gz(tmp_path / "A" / "h1" / "slug" / "S.jsonl.gz", [_typed("reap", "alpha"), _c("c1", 1), _c("c2", 2)])
    run = _cli("--archive", tmp_path / "A", "--overhead", "--json")
    assert run.returncode == 0, run.stderr
    objs = [json.loads(ln) for ln in run.stdout.splitlines()]
    assert [o["project"] for o in objs] == ["alpha"]
    assert objs[0]["sources"] == [{"cwd_slug": "slug", "host": "h1", "session": "S"}]


def test_cli_overhead_text_non_ascii_cwd(tmp_path, monkeypatch):
    """A cwd the locale codec cannot encode must not kill the text report (improve S3)."""
    d = tmp_path / "s"
    _write(d / "S.jsonl", [_c("c1", 1, cwd="/work/ñ/ø")])
    monkeypatch.setenv("PYTHONIOENCODING", "ascii")
    run = subprocess.run([sys.executable, str(SCRIPT), "--transcripts", str(d), "--overhead", "--summary"],
                         capture_output=True)
    assert run.returncode == 0, run.stderr
    assert run.stdout.decode("utf-8").startswith("(unassigned) /work/ñ/ø: ")


def test_under_identity_walks_physical_parents(tmp_path):
    """Spec 8.1: a P whose .. leaves R is not under R, nor is a symlinked subdir of R pointing outside it."""
    alpha, out = tmp_path / "w" / "alpha", tmp_path / "out"
    (tmp_path / "w" / "beta").mkdir(parents=True)
    alpha.mkdir()
    out.mkdir()
    assert cr._under(str(alpha / ".." / "beta"), str(alpha)) is False
    try:
        (alpha / "lnk").symlink_to(out)
    except OSError:
        pytest.skip("no symlinks on this host")
    assert cr._under(str(alpha / "lnk"), str(alpha)) is False


def test_project_dirs_empty_worktree_root_gets_the_default():
    """An empty worktree_root reads as unset, as scripts/lib/trust.sh does (review minor 4)."""
    _config_dirs({"alpha": {"source_dir": "/work/alpha", "worktree_root": ""}})
    assert ("/work/alpha-wt", "alpha") in cr.project_dirs(cr._project_tables())


def test_overhead_launched_subagent_without_launch_cwd_uses_its_own(tmp_path):
    """A launch record with no cwd places its subagent by the subagent file's cwd (review minor 2)."""
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", [_call("c1", _usage(inp=1), _tool("a1", "Agent", description="x"))])
    _subagent(d / "S.jsonl", "agent-a1", "a1", [_in(_call("s1", _usage(out=10)), "/work/beta")])
    ov = _collect_ov(d)[2]
    assert sum(r.sub for r in ov[("project", "beta")].steps.values()) == 50
    assert _ov(ov)["(unassigned) (no cwd)"] == (1, 1.0, (0, 0, 1))


# --- Issue-735: raw per-model token counts in --json --------------------------
# Every expected count is a literal from the fixture; the weights are written
# here, not read from cr.WEIGHTS (pothole: two sides sharing a source).

W735 = {"input": 1.0, "cache_read": 0.1, "cache_write_5m": 1.25, "cache_write_1h": 2.0, "output": 5.0}
RAW_ORDER = ("input", "cache_read", "cache_write_5m", "cache_write_1h", "output")


def _mcall(mid, usage, model, *tool_uses):
    """_call with message.model set (None leaves it absent)."""
    rec = _call(mid, usage, *tool_uses)
    if model is not None:
        rec["message"]["model"] = model
    return rec


def _raw(model, inp=0, read=0, w5=0, w1=0, out=0):
    return {"cache_read": read, "cache_write_1h": w1, "cache_write_5m": w5, "input": inp, "model": model,
            "output": out}


def _weighted(raw):
    return sum(W735[k] * r[k] for r in raw for k in RAW_ORDER)


def test_raw_counts_agree_with_call_cost():
    split = _usage(inp=1, read=10, w5=4, w1=2, out=1)
    nosplit = {"cache_creation_input_tokens": 4}
    nones = {"input_tokens": None, "cache_read_input_tokens": None, "cache_creation_input_tokens": 8,
             "cache_creation": {"ephemeral_5m_input_tokens": 8, "ephemeral_1h_input_tokens": None},
             "output_tokens": 2}
    assert cr.RAW_CLASSES == RAW_ORDER
    assert cr.raw_counts(split) == (1, 10, 4, 2, 1)
    assert cr.raw_counts(nosplit) == (0, 0, 4, 0, 0)
    assert cr.raw_counts(nones) == (0, 0, 8, 0, 2)
    # pre-#735 literals of call_cost: 1 + 1 + 5 + 4 + 5, 4 * 1.25, 8 * 1.25 + 2 * 5
    assert [cr.call_cost(u) for u in (split, nosplit, nones)] == [16.0, 5.0, 20.0]
    for u in (split, nosplit, nones):
        assert sum(W735[k] * n for k, n in zip(RAW_ORDER, cr.raw_counts(u))) == cr.call_cost(u)


def _two_model_session(d):
    _write(d / "S.jsonl", [
        *_dispatch("n1", "alpha", "Issue-4", 9, "implement", "d0"),
        _mcall("m1", _usage(inp=10, out=2), "claude-a", _tool("a1", "Agent", description="x", model="opus")),
        _mcall("m2", _usage(read=30, w5=4), "claude-a"),
    ])
    _subagent(d / "S.jsonl", "agent-a1", "a1", [
        _mcall("s1", _usage(read=100, w1=4), "claude-b"),
        _mcall("s2", _usage(out=1), "claude-b"),
    ])


def test_cli_json_raw_two_models(tmp_path):
    """AC2: main calls on model A and a subagent on model B give two raw entries summing to total."""
    d = tmp_path / "s"
    _two_model_session(d)
    run = _cli("--transcripts", d, "--json")
    assert run.returncode == 0, run.stderr
    (o,) = [json.loads(ln) for ln in _lines(run.stdout)]
    assert (o["project"], o["issue"]) == ("alpha", "Issue-4")
    assert o["raw"] == [_raw("claude-a", inp=10, read=30, w5=4, out=2), _raw("claude-b", read=100, w1=4, out=1)]
    # 10 + 3 + 5 + 10 = 28 main; 10 + 8 + 5 = 23 sub
    assert (o["main"], o["subagents"], o["total"]) == (28.0, 23.0, 51.0)
    assert _weighted(o["raw"]) == o["total"]
    assert list(o["raw"][0]) == sorted(o["raw"][0])


def test_cli_json_raw_counted_once(tmp_path):
    root = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects"
    recs = _sid([*_dispatch("n1", "alpha", "Issue-4", 9, "implement", "d0"),
                 _mcall("m1", _usage(inp=3, out=1), "claude-a", _tool("a1", "Agent", description="x"))], "S")
    _write(root / "c--src-x" / "S.jsonl", recs, mtime=1_000_000)
    _subagent(root / "c--src-x" / "S.jsonl", "agent-a1", "a1", [
        _mcall("s1", _usage(out=1), "claude-b"),
        _mcall("s1", _usage(out=5), "claude-b"),   # a growing usage under one id: the last counts
    ])
    a = tmp_path / "store"
    for h in ("h1", "h2"):
        _gz(a / h / "c--src-x" / "S.jsonl.gz", recs, mtime=1_000_000)
    run = _cli("--archive", a, "--all-dirs", "--json")
    assert run.returncode == 0, run.stderr
    (o,) = [json.loads(ln) for ln in _lines(run.stdout)]
    assert o["raw"] == [_raw("claude-a", inp=3, out=1), _raw("claude-b", out=5)]
    assert o["total"] == 33.0


def test_cli_json_raw_unknown_model(tmp_path):
    d = tmp_path / "s"
    _write(d / "S.jsonl", [
        *_dispatch("n1", "alpha", "Issue-4", 9, "implement", "d0"),
        _mcall("m1", _usage(inp=7), None, _tool("a1", "Agent", description="x", model="opus")),
        _mcall("m2", _usage(inp=1), ""),
        _mcall("m3", _usage(inp=2), 42),
    ])
    run = _cli("--transcripts", d, "--json")
    assert run.returncode == 0, run.stderr
    (o,) = [json.loads(ln) for ln in _lines(run.stdout)]
    assert o["raw"] == [_raw("(unknown)", inp=10)]


def test_cli_json_raw_skips_all_zero_model(tmp_path):
    d = tmp_path / "s"
    _write(d / "S.jsonl", [
        *_dispatch("n1", "alpha", "Issue-4", 9, "implement", "d0"),
        _mcall("m1", _usage(inp=7), "claude-a"),
        _mcall("m2", _usage(), "<synthetic>"),
    ])
    run = _cli("--transcripts", d, "--json")
    (o,) = [json.loads(ln) for ln in _lines(run.stdout)]
    assert o["calls"] == 2
    assert o["raw"] == [_raw("claude-a", inp=7)]


def test_overhead_json_raw_sums_to_start_pair(tmp_path):
    _config_dirs(OVH_CONFIG)
    d = tmp_path / "s"
    _write(d / "S.jsonl", [
        _in(_mcall("c1", _usage(inp=1), "claude-a"), "/work/alpha"),
        _in(_mcall("c2", _usage(out=2), "claude-b", _tool("a1", "Agent", description="x")), "/work/beta"),
        _in(_mcall("c3", _usage(read=10), "claude-a"), "/home/op"),
    ])
    _subagent(d / "S.jsonl", "agent-a1", "a1", [_in(_mcall("s1", _usage(w5=4), "claude-b"), "/work/beta")])
    ovh = _cli("--transcripts", d, "--overhead", "--json")
    assert ovh.returncode == 0, ovh.stderr
    objs = [json.loads(ln) for ln in _lines(ovh.stdout)]
    assert [(o["project"], o["raw"]) for o in objs] == [
        ("alpha", [_raw("claude-a", inp=1)]),
        ("beta", [_raw("claude-b", w5=4, out=2)]),
        ("(unassigned)", [_raw("claude-a", read=10)]),
    ]
    (pair,) = [json.loads(ln) for ln in _lines(_cli("--transcripts", d, "--json").stdout)]
    assert pair["raw"] == [_raw("claude-a", inp=1, read=10), _raw("claude-b", w5=4, out=2)]
    assert _weighted(pair["raw"]) == pair["total"] == 17.0


def test_collect_fills_skipped(tmp_path, capsys):
    """#735: collect(skipped=) receives (path, message) for each skipped or truncated file; stderr unchanged."""
    d = tmp_path / "d"
    _write(d / "A.jsonl", [*_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"), _call("c1", _usage(inp=1))])
    (d / "broken.jsonl").mkdir(parents=True)
    (d / "A" / "subagents" / "agent-bad.jsonl").mkdir(parents=True)
    t = d / "T.jsonl.gz"
    t.write_bytes(gzip.compress(b'{"usage": 1}\n' * 40)[:-12])
    got: list = []
    rows, _ = cr.collect([d], None, skipped=got)
    assert sum(r.calls for r in rows[("alpha", "Issue-4")].values()) == 1
    err = [ln[len("cost-report: "):] for ln in capsys.readouterr().err.splitlines()]
    assert sorted(m for _, m in got) == sorted(err)
    assert sorted(p for p, _ in got) == sorted(str(x) for x in (d / "A" / "subagents" / "agent-bad.jsonl",
                                                               d / "broken.jsonl", t))
    assert {m.split(" ", 1)[0] for _, m in got} == {"skipped", "truncated"}


# --- --since (#1229) -------------------------------------------------------------

_ms_spec = importlib.util.spec_from_file_location("milestones_for_since", REPO / "scripts" / "lib" / "milestones.py")
ms = importlib.util.module_from_spec(_ms_spec)
_ms_spec.loader.exec_module(ms)


def _utc(*parts):
    return datetime(*parts, tzinfo=timezone.utc).timestamp()


SINCE_FORMS = [
    ("2026-11-20", _utc(2026, 11, 20)),
    ("2026-11-20T10:30:00Z", _utc(2026, 11, 20, 10, 30)),
    ("2026-11-20T10:30:00+02:00", _utc(2026, 11, 20, 8, 30)),
    ("2026-11-20T10:30:00-05:00", _utc(2026, 11, 20, 15, 30)),
    ("2026-11-20T10:30:00", _utc(2026, 11, 20, 10, 30)),
    ("2026-11-20T10:30", _utc(2026, 11, 20, 10, 30)),
    ("2026-11-20T23:30:00-01:00", _utc(2026, 11, 21, 0, 30)),
    ("2026-11-20T10:30+23:59", _utc(2026, 11, 19, 10, 31)),
    ("2026-11-20T10:30-00:00", _utc(2026, 11, 20, 10, 30)),
]


@pytest.mark.parametrize("value,expected", SINCE_FORMS + [
    ("2026-11-20\r", _utc(2026, 11, 20)),
    (" 2026-11-20\n", _utc(2026, 11, 20)),
])
def test_since_epoch_forms(value, expected):
    assert cr.since_epoch(value) == expected


@pytest.mark.parametrize("value,_", SINCE_FORMS)
def test_since_epoch_agrees_with_milestones(value, _):
    assert cr.since_epoch(value) == ms.utc_instant(value).replace(tzinfo=timezone.utc).timestamp()


SINCE_MALFORMED = [
    "", "yesterday", "20261120", "2026-11-20 10:30", "2026-11-20T10:30:00.5Z", "2026-13-01",
    "2026-02-30", "2026-11-20T24:00", "2026-11-20T10:30+0200", "2026-11-20T10:30+24:00",
    "2026-11-20T10:30+05:60",
]


@pytest.mark.parametrize("value", SINCE_MALFORMED)
def test_cli_since_malformed_is_usage_error(tmp_path, value):
    r = _cli("--transcripts", tmp_path, "--issue", "4", "--summary", "--since", value)
    assert r.returncode == 2, r.stderr
    assert r.stdout == ""
    assert "error: argument --since: not a date or ISO time" in r.stderr
    assert "Traceback" not in r.stderr


def test_cli_since_empty_equals_spelling_is_usage_error(tmp_path):
    r = _cli("--transcripts", tmp_path, "--issue", "4", "--summary", "--since=")
    assert r.returncode == 2
    assert r.stdout == ""
    assert "error: argument --since: not a date or ISO time" in r.stderr


def test_cli_since_refused_combinations(tmp_path):
    r = _cli("--transcripts", tmp_path, "--since", "2026-11-20", "--summary")
    assert (r.returncode, r.stdout) == (2, "")
    assert "--since needs --issue" in r.stderr
    r = _cli("--transcripts", tmp_path, "--overhead", "--since", "2026-11-20")
    assert (r.returncode, r.stdout) == (2, "")
    assert "--overhead does not take --since" in r.stderr


@pytest.mark.parametrize("value", ["2026-11-20T10:30+24:00", "2026-11-20T10:30+05:60"])
def test_since_departs_from_milestones_on_known_inputs(value):
    # cost-report refuses offsets past 23:59 that milestones' timedelta arithmetic accepts.
    ms.utc_instant(value)
    with pytest.raises(ValueError):
        cr.since_epoch(value)


def test_since_and_milestones_both_accept_a_trailing_newline():
    assert cr.since_epoch("2026-11-20\n") == ms.utc_instant("2026-11-20\n").replace(tzinfo=timezone.utc).timestamp()


@pytest.mark.parametrize("value,expected", [
    ("0001-01-01T00:00+00:01", _utc(1, 1, 1) - 60),
    ("9999-12-31T23:59-00:01", _utc(9999, 12, 31, 23, 59) + 60),
])
def test_since_epoch_year_bounds_do_not_overflow(tmp_path, value, expected):
    # The offset is applied to the epoch float, so an instant just past the datetime range is no traceback.
    assert cr.since_epoch(value) == expected
    r = _cli("--transcripts", tmp_path, "--issue", "4", "--summary", "--since", value)
    assert "Traceback" not in r.stderr
    assert r.returncode == 1


# --- --since skip rule (#1229) ----------------------------------------------------

ANCHOR = "2026-10-01"
A = T0.timestamp()
DAY = 86400
CUT = A - DAY


def _stamp(top, epoch, recent=()):
    """mtime `epoch` on top and on every file under its subagents dir, then A + 2*DAY on each
    path in `recent` (relative to that subagents dir)."""
    subs = top.parent / cr.session_key(top) / "subagents"
    for f in [top, *(p for p in subs.rglob("*") if p.is_file())]:
        os.utime(f, (epoch, epoch))
    for rel in recent:
        os.utime(subs / rel, (A + 2 * DAY, A + 2 * DAY))


def _with_agent(top, records, tid, sub_name, sub_records, epoch, recent=()):
    """A session `top` launching Agent `tid`, with subagents/<sub_name>.jsonl and its .meta.json."""
    _write(top, [*records, _agent("L" + tid, tid)])
    _subagent(top, sub_name, tid, sub_records)
    _stamp(top, epoch, recent)


def _since_store(root):
    """Fixture 1 under root (CLAUDE_CONFIG_DIR/projects): X and Y are recent, Z holds old sessions."""
    X, Y, Z = root / "X", root / "Y", root / "Z"
    _time_fixture(X)
    _stamp(X / "S.jsonl", A + 2 * DAY)
    _write(X / "L.jsonl", _pair_records("alpha", "Issue-4", "dup1", inp=5), mtime=A + 2 * DAY)
    _gz(Y / "L.ab12cd.jsonl.gz", _pair_records("alpha", "Issue-4", "dup1", inp=5), mtime=A + DAY)
    _draft_session(Y, mtime=A + 3 * DAY)
    (Y / "broken.jsonl").mkdir()
    os.utime(Y / "broken.jsonl", (A + DAY, A + DAY))
    # Old and skipped: O (beta, with a subagent), R (an archive-shaped beta copy), F (pre-issue call p1).
    _with_agent(Z / "O.jsonl", _pair_records("beta", "Issue-7", "o1"), "oa1", "agent-o",
                [_call("os1", _usage(out=3))], A - 3 * DAY)
    _gz(Z / "R.jsonl.gz", _pair_records("beta", "Issue-8", "r1"), mtime=A - 3 * DAY)
    _write(Z / "F.jsonl", _pair_records("gamma", "Issue-9", "p1"), mtime=A - 3 * DAY)
    # Old top files with one recent file under subagents: read.
    _with_agent(Z / "P.jsonl", _pair_records("gamma", "Issue-9", "pp1"), "pa1", "agent-p",
                [_call("ps1", _usage(out=2))], A - 3 * DAY, recent=["agent-p.jsonl"])
    _with_agent(Z / "Q.jsonl", _pair_records("gamma", "Issue-9", "qq1"), "qa1", "agent-q",
                [_call("qs1", _usage(out=2))], A - 3 * DAY, recent=["agent-q.meta.json"])
    # A recent copy of p1, then a target-pair call.
    _write(X / "F2.jsonl", [*_pair_records("gamma", "Issue-9", "p1"),
                            *_pair_records("alpha", "Issue-4", "f2", tid="b2")], mtime=A + 2 * DAY)
    return [X, Y, Z]


def test_collect_since_skips_only_wholly_old_sessions(tmp_path):
    d = tmp_path / "d"
    _with_agent(d / "O.jsonl", _pair_records("o", "Issue-1", "o1"), "a1", "agent-o", [_call("os", _usage(out=1))], A - 3 * DAY)
    _with_agent(d / "P.jsonl", _pair_records("p", "Issue-1", "p1"), "a2", "agent-p", [_call("ps", _usage(out=1))],
                A - 3 * DAY, recent=["agent-p.jsonl"])
    _with_agent(d / "Q.jsonl", _pair_records("q", "Issue-1", "q1"), "a3", "agent-q", [_call("qs", _usage(out=1))],
                A - 3 * DAY, recent=["agent-q.meta.json"])
    _with_agent(d / "W.jsonl", _pair_records("w", "Issue-1", "w1"), "a4", "agent-w", [_call("ws", _usage(out=1))], A - 3 * DAY)
    _write(d / "W" / "subagents" / "workflows" / "wf_x" / "agent-w2.jsonl", [_call("ws2", _usage(out=1))])
    _stamp(d / "W.jsonl", A - 3 * DAY, recent=["workflows/wf_x/agent-w2.jsonl"])
    _write(d / "N.jsonl", _pair_records("n", "Issue-1", "n1"), mtime=A + DAY)
    u = []
    rows, _ = cr.collect([d], None, written_since=CUT, unread=u)
    assert u == [d / "O.jsonl"]
    assert {k[0] for k in rows if k[1] == "Issue-1"} == {"p", "q", "w", "n"}


def test_collect_since_never_opens_a_skipped_file(tmp_path, monkeypatch):
    d = tmp_path / "d"
    _with_agent(d / "O.jsonl", _pair_records("o", "Issue-1", "o1"), "a1", "agent-o", [_call("os", _usage(out=1))], A - 3 * DAY)
    _with_agent(d / "P.jsonl", _pair_records("p", "Issue-1", "p1"), "a2", "agent-p", [_call("ps", _usage(out=1))],
                A - 3 * DAY, recent=["agent-p.jsonl"])
    opened = _spy_open(monkeypatch)
    cr.collect([d], None, written_since=CUT, unread=[])
    assert d / "O.jsonl" not in opened and d / "O" / "subagents" / "agent-o.jsonl" not in opened
    assert d / "P.jsonl" in opened and d / "P" / "subagents" / "agent-p.jsonl" in opened


def test_collect_since_reads_a_file_appended_after_the_cutoff(tmp_path):
    d = tmp_path / "d"
    f = d / "Live.jsonl"
    _write(f, [_call("x0", _usage(inp=1))], mtime=CUT - DAY)
    with open(f, "a", encoding="utf-8") as h:
        for r in _pair_records("alpha", "Issue-4", "live1"):
            h.write(json.dumps(r) + "\n")
    u = []
    rows, _ = cr.collect([d], None, written_since=CUT, unread=u)
    assert u == []
    assert _calls(rows, ("alpha", "Issue-4")) == 1


def test_collect_since_unstatable_session_is_read(tmp_path):
    d = tmp_path / "d"
    d.mkdir()
    try:
        os.symlink(d / "missing.jsonl", d / "X.jsonl")
    except OSError:
        pytest.skip("cannot create a symlink here")
    u, skipped = [], []
    cr.collect([d], None, written_since=CUT, unread=u, skipped=skipped)
    assert u == []
    assert [p for p, m in skipped] == [str(d / "X.jsonl")]
    assert skipped[0][1].startswith("skipped ")


@pytest.mark.skipif(os.name == "nt" or (hasattr(os, "geteuid") and os.geteuid() == 0),
                    reason="needs an unlistable directory: not as root, not on Windows")
def test_collect_since_unlistable_subagent_dir_is_read(tmp_path):
    d = tmp_path / "d"
    _with_agent(d / "O.jsonl", _pair_records("o", "Issue-1", "o1"), "a1", "agent-o", [_call("os", _usage(out=1))], A - 3 * DAY)
    locked = d / "O" / "subagents" / "workflows"
    _write(locked / "agent-z.jsonl", [_call("zs", _usage(out=1))])
    locked.chmod(0)
    try:
        u = []
        cr.collect([d], None, written_since=CUT, unread=u)
        assert u == []
    finally:
        locked.chmod(0o755)


def test_collect_since_leaves_skipped_list_alone(tmp_path, capsys):
    d = tmp_path / "d"
    _write(d / "O1.jsonl", _pair_records("o", "Issue-1", "o1"), mtime=A - 3 * DAY)
    _write(d / "O2.jsonl", _pair_records("o", "Issue-1", "o2"), mtime=A - 3 * DAY)
    u, skipped = [], []
    cr.collect([d], None, written_since=CUT, unread=u, skipped=skipped)
    assert skipped == [] and len(u) == 2
    assert "cost-report: " not in capsys.readouterr().err


@pytest.mark.parametrize("form", ["2026-10-01", "2026-10-01T00:00:00Z", "2026-10-01T02:00:00+02:00", "2026-10-01T00:00:00"])
def test_cli_since_margin_edges(tmp_path, form):
    d = tmp_path / "d"
    _write(d / "E1.jsonl", _pair_records("alpha", "Issue-4", "e1"), mtime=CUT)
    _write(d / "E2.jsonl", _pair_records("alpha", "Issue-4", "e2", tid="b2"), mtime=CUT - 1)
    r = _cli("--transcripts", d, "--project", "alpha", "--issue", "4", "--summary", "--since", form)
    assert r.returncode == 0, r.stderr
    assert "over 1 session(s)" in [ln for ln in r.stdout.splitlines() if ln.startswith("alpha/")][0]
    assert r.stderr.splitlines() == [f"cost-report: since {form}: 1 session(s) not read"]


STEP22 = ("--project", "alpha", "--issue", "Issue-4", "--summary", "--time")


def _without_count(stderr):
    return [ln for ln in stderr.splitlines() if not ln.startswith("cost-report: since ")]


def test_cli_since_step22_shape_matches_without(tmp_path):
    _since_store(cr.transcripts_root())
    r0, r1 = _cli(*STEP22), _cli(*STEP22, "--since", ANCHOR)
    assert r1.returncode == r0.returncode == 0, r0.stderr
    assert r1.stdout == r0.stdout
    labels = [ln.split(":")[0] for ln in _strip_1167_text(r0.stdout).splitlines()]
    assert labels == ["time rule", "alpha/Issue-4", "alpha/Issue-4 time", "(no project)/Issue-4", "(no project)/Issue-4 time"]
    assert _without_count(r1.stderr) == r0.stderr.splitlines()
    assert [ln for ln in r1.stderr.splitlines() if ln.startswith("cost-report: since ")] == [
        "cost-report: since 2026-10-01: 3 session(s) not read"]
    assert any(ln.startswith("cost-report: skipped ") and "broken.jsonl" in ln for ln in r0.stderr.splitlines())


def test_cli_since_step22_hint_path_matches_without(tmp_path):
    _since_store(cr.transcripts_root())
    args = ("--project", "gamma", *STEP22[2:])
    r0, r1 = _cli(*args), _cli(*args, "--since", ANCHOR)
    assert r0.returncode == r1.returncode == 1
    assert r0.stdout == r1.stdout == ""
    assert _without_count(r1.stderr) == r0.stderr.splitlines()
    for r in (r0, r1):
        assert "cost-report: no calls attributed to gamma/Issue-4" in r.stderr
        assert "cost-report: hint: (no project)/Issue-4: " in r.stderr


def test_collect_since_duplicate_counted_once(tmp_path):
    dirs = _since_store(tmp_path / "p")
    r0, _ = cr.collect(dirs, None)
    r1, _ = cr.collect(dirs, None, written_since=CUT, unread=[])
    for key in (("alpha", "Issue-4"), (NP, "Issue-4")):
        assert _rows_equal({key: r0[key]}, {key: r1[key]})
    assert _calls(r1, ("alpha", "Issue-4")) == 9


def test_collect_since_skipped_copy_moves_no_call_into_the_target(tmp_path):
    dirs = _since_store(tmp_path / "p")
    r0, _ = cr.collect(dirs, None)
    u = []
    r1, _ = cr.collect(dirs, None, written_since=CUT, unread=u)
    assert dirs[2] / "F.jsonl" in u
    assert _rows_equal({k: r0[k] for k in (("alpha", "Issue-4"), ("gamma", "Issue-9"))},
                       {k: r1[k] for k in (("alpha", "Issue-4"), ("gamma", "Issue-9"))})
    # gamma/Issue-9's main calls are p1 once, pp1 and qq1 in both runs (subagent cost is not a call).
    assert _calls(r1, ("gamma", "Issue-9")) == _calls(r0, ("gamma", "Issue-9")) == 3


def test_cli_since_drops_an_older_unattributed_issue_command(tmp_path):
    root = cr.transcripts_root()
    _since_store(root)
    _write(root / "Z" / "D.jsonl", [_typed("draft", "Issue-4"), _call("dm1", _usage(inp=40))], mtime=A - 5 * DAY)
    r0, r1 = _cli(*STEP22), _cli(*STEP22, "--since", ANCHOR)
    alpha = lambda r: [ln for ln in r.stdout.splitlines() if ln.startswith("alpha/Issue-4")]
    side = lambda r: [ln for ln in r.stdout.splitlines() if ln.startswith("(no project)/Issue-4: ")][0]
    assert alpha(r0) == alpha(r1)
    assert "over 2 session(s)" in side(r0) and "over 1 session(s)" in side(r1)
    assert "cost-report: since 2026-10-01: 4 session(s) not read" in r1.stderr.splitlines()


def test_collect_since_known_drops_an_unconfigured_project_named_only_in_a_skipped_file(tmp_path):
    d = tmp_path / "d"
    _write(d / "Old.jsonl", _pair_records("gamma", "Issue-1", "g1"), mtime=A - 3 * DAY)
    _write(d / "New.jsonl", [_typed("draft", "gamma Issue-9"), _call("n1", _usage(inp=4))], mtime=A + DAY)
    r0, _ = cr.collect([d], None)
    r1, _ = cr.collect([d], None, written_since=CUT, unread=[])
    assert ("gamma", "Issue-9") in r0 and (NP, "Issue-9") in r1
    _config(["gamma"])
    r1, _ = cr.collect([d], None, written_since=CUT, unread=[])
    assert ("gamma", "Issue-9") in r1


def test_collect_since_unknown_typed_project_can_fall_into_the_target_pair(tmp_path):
    # The accepted `known` caveat (#1229) reaches the target pair: once the skipped file that
    # alone names gamma is not read, `gamma Issue-4` has no project and keeps the pair in force.
    d = tmp_path / "d"
    _config(["alpha"])
    _write(d / "Old.jsonl", _pair_records("gamma", "Issue-1", "g1"), mtime=A - 3 * DAY)
    _write(d / "New.jsonl", [*_pair_records("alpha", "Issue-4", "a1"),
                             _typed("draft", "gamma Issue-4"), _call("x1", _usage(inp=100))], mtime=A + DAY)
    r0, _ = cr.collect([d], None)
    r1, _ = cr.collect([d], None, written_since=CUT, unread=[])
    assert ("gamma", "Issue-4") in r0 and ("gamma", "Issue-4") not in r1
    assert _calls(r1, ("alpha", "Issue-4")) == _calls(r0, ("alpha", "Issue-4")) + 1


@pytest.mark.parametrize("mode", [("--summary",), ("--json",), (), ("--summary", "--time")])
def test_cli_since_zero_count_and_output_modes(tmp_path, mode):
    d = _time_fixture(tmp_path / "d")
    _stamp(d / "S.jsonl", A + DAY)
    args = ("--transcripts", d, "--issue", "4", *mode)
    r0, r1 = _cli(*args), _cli(*args, "--since", ANCHOR)
    assert r0.returncode == r1.returncode == 0, r0.stderr
    assert r0.stdout == r1.stdout
    assert r1.stderr.splitlines() == ["cost-report: since 2026-10-01: 0 session(s) not read"]


def test_cli_since_reads_an_archive(tmp_path):
    store = tmp_path / "store"
    _gz(store / "h1" / "x" / "S1.jsonl.gz", _pair_records("alpha", "Issue-4", "s1"), mtime=A + DAY)
    r0 = _cli("--archive", store, "--issue", "4", "--summary")
    r1 = _cli("--archive", store, "--issue", "4", "--summary", "--since", ANCHOR)
    assert r0.returncode == r1.returncode == 0, r0.stderr
    assert r0.stdout == r1.stdout
    assert r1.stderr.splitlines() == ["cost-report: since 2026-10-01: 0 session(s) not read"]


# --- Issue-1167: time per step and labelled waits (--time) -------------------

# Task 1: captured on the unchanged tree (40ed8be4's cost-report.py) by
# analysis/2026-12-11-t1-goldens-at-head-run.txt; never from new code.
GOLDEN_TIME_FULL = (
    'Token cost by step, from <DIR>\n'
    'input-token equivalents, weighted by price vs base input: cache read 0.1, cache write 1.25 (5m) / 2 (1h), output 5\n'
    'time rule: idle_gap 5m, tool_gap 60m, attention_cap 15m\n'
    '\n'
    'alpha/Issue-4: 0.0M input-token equivalents over 1 session(s), 7 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
    'alpha/Issue-4 time: agent wall 0.20h, agent busy 0.20h, operator 0.17h (4 operator events, 0 returns after absence, 1 by fallback)\n'
    '  step                   calls  peak ctx   main M   sub M  total M  share\n'
    '  implement                  7        0K     0.00    0.00     0.00   100%\n'
    '\n'
    'beta/Issue-5: 0.0M input-token equivalents over 1 session(s), 2 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
    'beta/Issue-5 time: agent wall 0.03h, agent busy 0.03h, operator 0.00h (1 operator events, 1 returns after absence, 0 by fallback)\n'
    '  step                   calls  peak ctx   main M   sub M  total M  share\n'
    '  pull                       2        0K     0.00    0.00     0.00   100%\n'
)
GOLDEN_TIME_SUMMARY = (
    'time rule: idle_gap 5m, tool_gap 60m, attention_cap 15m\n'
    'alpha/Issue-4: 0.0M input-token equivalents over 1 session(s), 7 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
    'alpha/Issue-4 time: agent wall 0.20h, agent busy 0.20h, operator 0.17h (4 operator events, 0 returns after absence, 1 by fallback)\n'
    'beta/Issue-5: 0.0M input-token equivalents over 1 session(s), 2 calls, peak context 0K (main 0.0M, subagents 0.0M)\n'
    'beta/Issue-5 time: agent wall 0.03h, agent busy 0.03h, operator 0.00h (1 operator events, 1 returns after absence, 0 by fallback)\n'
)
GOLDEN_TIME_JSON = (
    '{"agent_busy_s": 720.0, "agent_wall_s": 720.0, "calls": 7, "fallback_events": 1, "issue": "Issue-4", "main": 133.0, "operator_events": 4, "operator_s": 600.0, "peak_context": 100, "project": "alpha", "raw": [{"cache_read": 0, "cache_write_1h": 0, "cache_write_5m": 0, "input": 133, "model": "(unknown)", "output": 10}], "returns_after_absence": 0, "sessions": 1, "sources": [{"cwd_slug": "timefix", "host": "local", "session": "S"}], "subagents": 50.0, "time_rule": {"attention_cap_s": 900.0, "idle_gap_s": 300.0, "tool_gap_s": 3600.0}, "total": 183.0}\n'
    '{"agent_busy_s": 120.0, "agent_wall_s": 120.0, "calls": 2, "fallback_events": 0, "issue": "Issue-5", "main": 10.0, "operator_events": 1, "operator_s": 0.0, "peak_context": 7, "project": "beta", "raw": [{"cache_read": 0, "cache_write_1h": 0, "cache_write_5m": 0, "input": 10, "model": "(unknown)", "output": 0}], "returns_after_absence": 1, "sessions": 1, "sources": [{"cwd_slug": "timefix", "host": "local", "session": "S"}], "subagents": 0.0, "time_rule": {"attention_cap_s": 900.0, "idle_gap_s": 300.0, "tool_gap_s": 3600.0}, "total": 10.0}\n'
)


def _strip_1167_text(stdout):
    """Text output with #1167's additions removed: every ` busy by kind: ` line, and each per-step
    time block (a line starting `  step` that contains `busy h`, through the next blank line or EOF)."""
    out, skipping = [], False
    for ln in stdout.splitlines(keepends=True):
        if skipping:
            if ln.strip() == "":
                skipping = False
                out.append(ln)
            continue
        if ln.startswith("  step") and "busy h" in ln:
            skipping = True
            continue
        if " busy by kind: " in ln:
            continue
        out.append(ln)
    return "".join(out)


def _strip_1167_json(stdout):
    """--json lines with #1167's keys (busy_by_kind_s, steps) dropped, re-serialised as cost-report does."""
    out = []
    for ln in stdout.splitlines():
        o = json.loads(ln)
        o.pop("busy_by_kind_s", None)
        o.pop("steps", None)
        out.append(json.dumps(o, sort_keys=True) + "\n")
    return "".join(out)


def test_cli_time_outputs_match_pre_1167_goldens(tmp_path):
    d = _time_fixture(tmp_path / "timefix")
    full = _cli("--transcripts", d, "--time")
    summary = _cli("--transcripts", d, "--time", "--summary")
    js = _cli("--transcripts", d, "--time", "--json")
    assert (full.returncode, summary.returncode, js.returncode) == (0, 0, 0), (full.stderr, js.stderr)
    assert _strip_1167_text(full.stdout.replace(str(d), "<DIR>")) == GOLDEN_TIME_FULL
    assert _strip_1167_text(summary.stdout) == GOLDEN_TIME_SUMMARY
    assert _strip_1167_json(js.stdout) == GOLDEN_TIME_JSON
    ovh = _cli("--transcripts", _overhead_fixture(tmp_path), "--summary", "--time")
    assert ovh.returncode == 0, ovh.stderr
    assert _strip_1167_text(ovh.stdout) == GOLDEN_OVH_TIME_SUMMARY


# Task 2: the command classifier. Rows are the issue's AC commands, copied verbatim with
# `…`, `<repo>` and `<dir>` as /w/p, `<sha>` as 0a1b2c3 and `<branch>` as b; the
# scripts/next.sh and scripts/run-suite.sh rows use this repo's root as `<dir>`.

ROOT = str(REPO)
# Bodies pinned so the skip is load-bearing (Task 7 M2): unskipped, `suite` is a standalone word before the
# apostrophe in a top-level segment, and inside $(…) the apostrophe comes before the unbalanced `)`, so an
# unskipped body swallows everything after it.
HEREDOC_COMMIT = "git commit -F - <<'EOF'\nfix the suite runner: don't retry\nEOF\n"
SUB_HEREDOC_COMMIT = "git commit -m \"$(cat <<'EOF'\nfix the suite runner\ndon't retry 1)\nEOF\n)\""
P = pytest.param

KIND_ROWS = [
    # Kinds
    P("bats tests/x.bats", "", "tests", id="fg-bats"),
    P("H=$(git rev-parse HEAD); MSYS_NO_PATHCONV=1 wsl.exe bash -l /w/p/t9-wsl-suite.sh $H", "", "tests",
      id="bg-t9-wsl-suite"),
    P(f"bash {ROOT}/scripts/run-suite.sh", "", "tests", id="run-suite"),
    P('cd x && H=$(git rev-parse HEAD) && wsl.exe bash -l /w/p/t1002-wsl.sh "$H" suite | grep /w/p',
      "/w/p full suite (run-suite) stages", "tests", id="monitor-t1002"),
    P("tail -f x.log", "log lines", "other", id="monitor-no-row"),
    P("gh pr checks 9 --watch", "", "ci", id="gh-pr-checks"),
    P("for r in 1 2; do gh run watch $r; done", "", "ci", id="gh-run-watch-loop"),
    P("while true; do s=$(gh run list --branch b --json status); sleep 30; done", "", "ci", id="monitor-gh-run-list"),
    P(f"bash {ROOT}/scripts/next.sh", "", "devagent", id="next-sh"),
    P("git status", "", "git", id="git-status"),
    P("git add tests/x.bats", "", "git", id="git-add-bats"),
    P('git commit -m "fix suite"', "", "git", id="git-commit-suite"),
    P(HEREDOC_COMMIT + "bats tests/x.bats", "", "tests", id="heredoc-commit-then-bats"),
    P(HEREDOC_COMMIT.rstrip("\n"), "", "git", id="heredoc-commit-alone"),
    # Real suite commands
    P("python -m pytest -q", "", "tests", id="pytest"),
    P("python -X utf8 -m pytest -q", "", "tests", id="pytest-utf8"),
    P("CI=1 python -m pytest -q -rs tests/x.py", "", "tests", id="pytest-ci-env"),
    P("timeout 590 python3 -m pytest -q", "", "tests", id="pytest-timeout"),
    P("export LC_ALL=C.UTF-8; time bats tests/x.bats", "", "tests", id="time-bats"),
    P("time (bats tests/x.bats > out.txt)", "", "tests", id="time-subshell-bats"),
    P("H=$(git rev-parse HEAD); bats tests/x.bats", "", "tests", id="assign-then-bats"),
    P("wsl.exe -e bash -lc 'bash /w/p/t727-wsl-suite.sh 0a1b2c3'", "", "tests", id="wsl-e-bash-lc"),
    P("MSYS_NO_PATHCONV=1 wsl.exe bash -l /w/p/t1002-wsl.sh 0a1b2c3 suite 2>&1 | grep /w/p", "", "tests",
      id="t1002-suite-word"),
    P("bash /w/p/t885.sh bats tests/a.bats", "", "tests", id="t885-bats"),
    P("npm run test:unit", "", "tests", id="npm-run-test-unit"),
    P("cd /w/p/gantry; git check-attr eol -- x; python -m pytest tests/", "", "tests", id="gantry-pytest"),
    P("git commit -m x && wsl.exe bash -l /w/p/t782-wsl.sh 0a1b2c3 files tests/state.bats", "", "tests", id="t782"),
    P("git commit -m x && /w/p/run.sh '/w/p'", "Commit fixes and rerun full suite", "tests", id="commit-rerun-desc"),
    P("wsl.exe bash -l /w/p/wb.sh t1 tests/a.bats", "Run backend suites in WSL", "tests", id="wb-backend-suites"),
    P("wsl.exe bash -l /w/p/t713-wsl.sh 0a1b2c3", "Re-run full suite in WSL", "tests", id="t713"),
    P("wsl.exe bash -l /w/p/t601-wsl.sh 0a1b2c3 b matrix", "Issue-601 17-row mutation matrix (WSL)", "tests",
      id="t601-matrix"),
    P("bash /w/p/t950-mutrun.sh /w/p python /w/p", "Run all mutation rows in Git Bash at tip", "tests", id="t950-mutrun"),
    P("while true; do s=$(gh run view 1 --json status); sleep 30; done", "CI run (git bash + test suite) on PR #1",
      "ci", id="ci-run-desc-not-tests"),
    # Not matched
    P("sed -n 1,40p scripts/run-suite.sh", "", "other", id="sed-run-suite"),
    P("sed -n 1,9p scripts/next.sh", "", "other", id="sed-next"),
    P("grep -n pytest CONTRIBUTING.md", "", "other", id="grep-pytest"),
    P("command -v bats", "", "other", id="command-v-bats"),
    P("make 2>&1 | tee run-suite.log", "", "other", id="make-tee"),
    P("cd /w/p/devagent && ls", "", "other", id="cd-ls"),
    P("cat out.txt", "Read run-suite failure output", "other", id="cat-desc"),
    P('[ -f tests/x.bats ] && git commit -m "add tests"', "Commit the new tests", "git", id="test-bracket-commit"),
]


@pytest.mark.parametrize("command,description,expected", KIND_ROWS)
def test_command_kind_rows(command, description, expected):
    assert cr.command_kind(command, description) == expected


EXTRA_ROWS = [
    P('jq -e x <<<"$s"; bats t.bats', "", "tests", id="here-string"),
    P("# bats\nls", "run suite", "other", id="comment-then-read"),
    P("bats \\\ntests/x.bats", "", "tests", id="continuation"),
    P("bash /w/scripts/no-such.sh", "", "other", id="no-such"),
    P("bash /w/myscripts/next.sh", "", "other", id="myscripts"),
    P("cp scripts/lib/_toml.py /tmp/x", "", "devagent", id="cp-toml"),
    P("env FOO=1 nohup bats x.bats", "", "tests", id="env-nohup"),
    P("npm test", "", "tests", id="npm-test"),
    P("cargo test -q", "", "tests", id="cargo-test"),
    P("go test ./...", "", "tests", id="go-test"),
    P("ctest -j4", "", "tests", id="ctest"),
    P("bash tests/run", "", "tests", id="tests-run"),
    P("python3 tests/test_x.py", "", "tests", id="test-file-py"),
    P("glab ci status", "", "ci", id="glab-ci"),
    P(f"gh pr checks 1 && bash {ROOT}/scripts/next.sh", "", "ci", id="ci-before-devagent"),
    P(f"bash {ROOT}/scripts/run-suite.sh && gh pr checks 1", "", "tests", id="tests-before-ci"),
    P("wsl.exe -d Ubuntu -- bash -lc 'bats t.bats'", "", "tests", id="wsl-d"),
    P("x=$(bats t.bats)", "", "other", id="subst-decides-nothing"),
    P("wsl.exe bash -l /w/t1.sh", "RE-RUN FULL SUITE", "tests", id="desc-case"),
    P("make", "testing", "other", id="desc-words-whole"),
    P(SUB_HEREDOC_COMMIT, "", "git", id="sub-heredoc-commit"),
    P(SUB_HEREDOC_COMMIT + " && bats tests/x.bats", "", "tests", id="sub-heredoc-commit-then-bats"),
    P('for f in tests/*.bats; do git add "$f"; done', "", "git", id="for-loop-head"),
    # Task 8's top-ten check: a quoted `bash -c` string later in a segment is split too.
    P("$S/task-done /w/p/imPlan.md 5 0a1b2c3 -- bash -c 'bats tests/x.bats >/dev/null && shellcheck x.sh'",
      "Record Task 5 completion", "tests", id="bash-c-after-first-word"),
    P("git add x && git commit -qs -m y && /w/p/task-done P 2 b -- bash -c 'LC_ALL=C.UTF-8 bats --jobs 4 tests'",
      "Commit Task 2 and record completion", "tests", id="commit-then-task-done-bash-c"),
    P("ssh h bash -c 'ls'", "", "other", id="bash-c-read-inside"),
    # Task 8 run 2's top ten (redmr): mutation runs worded "mutations" and "mutant" are tests.
    P('cd /w/p && bash mutate.sh 2>&1; for f in a.sh; do git -C /w/r show x:$f | cmp -s - "$f" || echo "NOT: $f"; done',
      "Run all Git Bash mutations and verify scratch restores", "tests", id="mutations-desc"),
    P('cd /w/p && git status --porcelain && python3 /w/p/fixes.py . && git diff --stat && time bash /w/p/leg3-mutant.sh /w/p',
      "Apply round-3 fixes and run the leg-3 mutant check", "tests", id="mutant-desc"),
    P("echo ''& bats t.bats", "", "tests", id="amp-after-empty-quotes"),
]


@pytest.mark.parametrize("command,description,expected", EXTRA_ROWS)
def test_command_kind_extra_rows(command, description, expected):
    assert cr.command_kind(command, description) == expected


@pytest.mark.parametrize("task_id", [["bq1", "bq2"], {"a": 1}], ids=["list", "dict"])
def test_call_kind_taskoutput_malformed_task_id_is_other(task_id):
    # Tool input is recorded before Claude Code validates it, so a task_id may be any JSON value.
    assert cr.call_kind("TaskOutput", {"task_id": task_id}, {"to0": "tests"}, {"bq1": "to0"}) == "other"


# Task 8's laptop-dad top-ten check: a Monitor that only reads (tails a suite's log) takes the description test;
# the same command as Bash stays other.
MONITOR_TAIL = 'tail -n0 -F /w/p/suite.log | grep -E --line-buffered "^(ok|not ok)"'


@pytest.mark.parametrize("command,description,monitor,expected", [
    (MONITOR_TAIL, "Issue-1268 WSL full suite at ca7970b: stage lines", True, "tests"),
    (MONITOR_TAIL, "Issue-1268 WSL full suite at ca7970b: stage lines", False, "other"),
    (MONITOR_TAIL, "log lines", True, "other"),
    ("tail -F x.log; git status", "suite progress", True, "git"),
], ids=["monitor-read-desc", "bash-read-desc", "monitor-read-no-desc", "monitor-matched-no-fallback"])
def test_command_kind_monitor_read_fallback(command, description, monitor, expected):
    assert cr.command_kind(command, description, monitor=monitor) == expected


@pytest.mark.parametrize("command,expected", [
    (r"bash C:\src\devAgent\scripts\next.sh", "devagent"),
    ("git status", "git"),
], ids=["ps-backslash-path", "ps-git"])
def test_command_kind_powershell_rows(command, expected):
    assert cr.command_kind(command, "", powershell=True) == expected


def test_split_segments_and_substitutions():
    segs, subs = cr._split("a && b || c; d | e\n(f)")
    assert segs == [["a"], ["b"], ["c"], ["d"], ["e"], ["f"]]
    assert subs == []
    segs, _ = cr._split('echo "x && y"')
    assert segs == [["echo", "x && y"]]
    segs, _ = cr._split(HEREDOC_COMMIT + "bats tests/x.bats")
    assert segs == [["git", "commit", "-F", "-"], ["bats", "tests/x.bats"]]
    segs, subs = cr._split("H=$(git rev-parse HEAD); echo `date`")
    assert segs == [["H=$()"], ["echo", "$()"]]
    assert subs == ["git rev-parse HEAD", "date"]


@pytest.mark.parametrize("command", [
    "$(" * 25_000,
    '"' * 10_001,
    "cat <<EOF\n" + "x" * 50_000,
], ids=["unclosed-subst", "unbalanced-quotes", "unterminated-heredoc"])
def test_command_kind_hostile_input_linear(command):
    import time
    t0 = time.perf_counter()
    assert cr.command_kind(command, "") in cr.KINDS
    assert time.perf_counter() - t0 < 1.0


# Task 3: kinds in the Clock and TimeAcc. Each expected dict is every non-zero slot, in seconds,
# hand-computed from the fixture's minute offsets.

def _notify_task(task_id, tool_use_id=None):
    """A hand-back as Claude Code writes a Monitor event: <task-id>, and a <tool-use-id> only when given."""
    body = (f"<task-notification>\n<task-id>{task_id}</task-id>\n"
            + (f"<tool-use-id>{tool_use_id}</tool-use-id>\n" if tool_use_id else "")
            + "<event>line</event>\n</task-notification>")
    return _str(body, origin={"kind": "task-notification"})


def _kinds(acc):
    """A TimeAcc's (or StepTime's) non-zero kind slots as {(kind, "main"|"sub"): seconds}."""
    return {(k, w): acc.kinds[cr.kind_slot(k, w == "main")]
            for k in cr.KINDS for w in ("main", "sub") if acc.kinds[cr.kind_slot(k, w == "main")]}


def _sh(tid, command, **inp):
    return _call(f"m-{tid}", None, _tool(tid, "Bash", command=command, **inp))


def _monitor(tid, command, description="watch"):
    return _call(f"m-{tid}", None, _tool(tid, "Monitor", command=command, description=description))


def _started(tid, task):
    return _result(tid, f"Monitor started (task {task}, timeout 900000ms). Events arrive as notifications.")


BG_SUITE = "H=$(git rev-parse HEAD); MSYS_NO_PATHCONV=1 wsl.exe bash -l /w/p/t9-wsl-suite.sh $H"


def _kf_model(d):
    return _one(d, [_at(_call("c1", None), 0), _at(_call("c2", None), 2)])


def _kf_fg_bats(d):
    return _one(d, [_at(_sh("t1", "bats tests/x.bats"), 0), _at(_result("t1", "ok"), 3)])


def _kf_bg_suite(d):
    return _one(d, [
        _at(_sh("b1", BG_SUITE, run_in_background=True), 0),
        _at(_result("b1", "Command running in background with ID: bx1. Output is being written to: /tmp/x"), 1),
        _at(_end("e1"), 2), _at(_notify("b1"), 42),
    ])


def _kf_monitor_events(d):
    return _one(d, [
        _at(_monitor("mo1", "bash /w/scripts/run-suite.sh"), 0), _at(_started("mo1", "bq1"), 1),
        _at(_end("e1"), 2), _at(_notify_task("bq1"), 5), _at(_notify_task("bq1"), 8), _at(_notify_task("bq1"), 12),
    ])


def _kf_taskoutput(d):
    return _one(d, [
        _at(_monitor("mo1", "bash /w/scripts/run-suite.sh"), 0), _at(_started("mo1", "bq1"), 1),
        _at(_call("c2", None, _tool("to1", "TaskOutput", task_id="bq1", block=True)), 2),
        _at(_result("to1", "done"), 7),
    ])


def _kf_powershell(d):
    return _one(d, [_at(_call("c1", None, _tool("p1", "PowerShell", command="git status", description="st")), 0),
                    _at(_result("p1", "clean"), 1)])


def _kf_agent_unread(d):
    return _one(d, [_at(_agent("c1", "a1"), 0), _at(_result("a1", "done"), 5)])


def _kf_nested(d):
    d = _one(d, [
        *(_at(r, m) for r, m in zip(_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"), (0, 1))),
        _at(_agent("c1", "a1"), 2), _at(_result("a1", "done"), 32),
    ])
    _subagent(d / "s.jsonl", "agent-a", "a1", [
        _at(_str("go"), 2), _at(_agent("s1", "a2"), 3), _at(_result("a2", "done"), 31), _at(_end("s2"), 32),
    ])
    _subagent(d / "s.jsonl", "agent-n", "a2",
              [_at(_str("go"), 3)] + [_at(_call(f"n{m}", None), m) for m in (7, 11, 15, 19, 23, 27, 31)])
    return d


def _kf_sendmessage(d):
    return _one(d, [
        _at(_call("c1", None, _tool("sm1", "SendMessage", to="a1x", message="go on")), 0),
        _at(_result("sm1", "sent"), 1), _at(_end("e1"), 2), _at(_notify("sm1"), 7),
    ])


def _kf_idless_agent(d):
    d = _one(d, [
        _at(_agent("c1", "a1"), 0), _at(_result("a1", "Async agent launched successfully. agentId: ab12"), 1),
        _at(_end("e1"), 2), _at(_notify_task("ab12"), 12),
    ])
    _subagent(d / "s.jsonl", "agent-a", "a1", [_at(_str("go"), 0), _at(_end("s1"), 3)])
    return d


def _kf_read_unmatched(d):
    return _one(d, [
        _at(_call("c1", None, _tool("r1", "Read", file_path="x")), 0), _at(_result("r1", "text"), 1),
        _at(_end("e1"), 2), _at(_notify("zz"), 5), _at(_end("e2"), 6), _at(_peer(), 9),
    ])


def _kf_subagent_records(d):
    d = _one(d, [_at(_agent("c1", "a1"), 0), _at(_result("a1", "done"), 30)])
    _subagent(d / "s.jsonl", "agent-a", "a1", [
        _at(_str("go"), 0), _at(_sh("t1", "bats tests/x.bats"), 1), _at(_result("t1", "ok"), 4),
        _at(_monitor("mo9", "bash /w/scripts/run-suite.sh"), 5), _at(_started("mo9", "bq9"), 6),
        _at(_notify_task("bq9"), 10),
    ])
    return d


KIND_FIXTURES = [_kf_model, _kf_fg_bats, _kf_bg_suite, _kf_monitor_events, _kf_taskoutput, _kf_powershell,
                 _kf_agent_unread, _kf_nested, _kf_sendmessage, _kf_idless_agent, _kf_read_unmatched,
                 _kf_subagent_records]


def _np_kinds(tmp_path, fixture):
    return _kinds(_times([fixture(tmp_path / "k")])[(NP, NI)])


@pytest.mark.parametrize("fixture,expected", [
    (_kf_model, {("model", "main"): 120}),
    (_kf_fg_bats, {("tests", "main"): 180}),
    # 0-1 the call's own result, 1-2 the model, 2-42 the hand-back naming the call: tests.
    (_kf_bg_suite, {("tests", "main"): 60 + 2400, ("model", "main"): 60}),
    (_kf_taskoutput, {("tests", "main"): 60 + 300, ("model", "main"): 60}),
    (_kf_powershell, {("git", "main"): 60}),
    (_kf_agent_unread, {("agents", "main"): 300}),
    (_kf_sendmessage, {("agents", "main"): 60 + 300, ("model", "main"): 60}),
    # 0-1 is the linked wait on a1 (its file was read: not main); 2-12 names only the task id: main busy, agents.
    (_kf_idless_agent, {("model", "main"): 60, ("agents", "main"): 600, ("model", "sub"): 180}),
    (_kf_read_unmatched, {("other", "main"): 60 + 180 + 180, ("model", "main"): 120}),
    (_kf_subagent_records, {("model", "sub"): 60 + 60, ("tests", "sub"): 180 + 60 + 240}),
], ids=["model-interval", "foreground-bats-is-tests", "background-suite-wrapper-on-notification",
        "taskoutput-takes-task-kind", "powershell-git-status", "agent-launch-unread-is-agents",
        "sendmessage-handback-is-agents", "idless-agent-handback-read-is-main-agents",
        "read-and-unmatched-handback-are-other", "subagent-same-records-tagged-subagents"])
def test_kind_fixture(tmp_path, fixture, expected):
    assert _np_kinds(tmp_path, fixture) == expected


def test_kind_monitor_events_by_task_id(tmp_path):
    acc = _times([_kf_monitor_events(tmp_path / "k")])[(NP, NI)]
    # 0-1 the Monitor's result, then events 2-5, 5-8 and 8-12, each naming only <task-id>bq1.
    assert _kinds(acc) == {("tests", "main"): 60 + 180 + 180 + 240, ("model", "main"): 60}
    assert acc.busy == 720        # 40ed8be4's figure for this fixture: the busy rules are unchanged


@pytest.mark.parametrize("command,description,kind", [
    ('cd x && H=$(git rev-parse HEAD) && wsl.exe bash -l /w/p/t1002-wsl.sh "$H" suite | grep /w/p',
     "/w/p full suite (run-suite) stages", "tests"),
    ("tail -f x.log", "log lines", "other"),
    ("while true; do s=$(gh run list --branch b --json status); sleep 30; done", "CI status", "ci"),
    ("tail -n0 -F /w/p/suite.log | grep -E '^(ok|not ok)'", "Issue-1268 WSL full suite: stage lines", "tests"),
], ids=["t1002", "unknown", "gh-run-list", "tail-suite-log"])
def test_kind_monitor_rows(tmp_path, command, description, kind):
    d = _one(tmp_path, [_at(_monitor("mo1", command, description), 0), _at(_started("mo1", "bq1"), 2)])
    assert _kinds(_times([d])[(NP, NI)]) == {(kind, "main"): 120}


def test_kind_nested_agent_is_model_subagent(tmp_path):
    t = _times([_kf_nested(tmp_path / "k")])
    assert _kinds(t[("alpha", "Issue-4")]) == {("model", "sub"): 1800, ("model", "main"): 60}
    assert t[("alpha", "Issue-4")].busy == 1860
    # Only the dispatch wait (a next.sh call) has no pair.
    assert _kinds(t[(NP, NI)]) == {("devagent", "main"): 60}


def test_kinds_sum_to_busy_on_time_fixtures(tmp_path):
    dirs = [_time_fixture(tmp_path / "timefix")] + [f(tmp_path / f.__name__) for f in KIND_FIXTURES]
    for d in dirs:
        for pair, acc in _times([d]).items():
            assert sum(acc.kinds) == pytest.approx(acc.busy), (d.name, pair)
            assert acc.busy > 0 or pair == (NP, NI), (d.name, pair)


def test_time_memory_per_call_maps(tmp_path):
    """One Bash call per block: the per-file call -> kind map stays within test_time_memory_small_records' bound."""
    mb = int(os.environ.get("DEVAGENT_COST_REPORT_MEMORY_MB", "32"))
    d = tmp_path / "calls"
    d.mkdir()
    path = d / "calls.jsonl"
    try:
        blocks = _big_session(path, mb, filler="x" * 2048, stamp=True, bash=True)
        records = 2 * blocks + 2
        _, base = _peak(lambda: cr.collect([d], None))
        times = {}
        _, peak = _peak(lambda: cr.collect([d], None, timing=cr.TimeRules(), times=times))
        print(f"memory: {records} records, {blocks} calls, peak {base} without --time, {peak} with")
        assert peak <= 2 * base + 16 * records + 8 * 2**20
        assert times[("alpha", "Issue-4")].kinds[cr.kind_slot("tests", True)] > 0
    finally:
        path.unlink(missing_ok=True)


# Task 4: time per step.

ALPHA = ("alpha", "Issue-4")


def _skill(mid, tid, skill, usage=None):
    return _call(mid, usage, _tool(tid, "Skill", skill=skill))


def _alpha_head():
    """next.sh dispatches alpha/Issue-4 at implement: minute 0 the call, minute 1 its result."""
    return [_at(r, m) for r, m in zip(_dispatch("b0", "alpha", "Issue-4", 9, "implement", "d0"), (0, 1))]


def _step_times(dirs, **rules):
    """({pair: TimeAcc}, {pair: {step: StepTime}}) for dirs."""
    times, steps = {}, {}
    cr.collect(list(dirs), None, timing=cr.TimeRules(**rules), times=times, step_times=steps)
    return times, steps


def _sf_two_steps(d):
    """implement 1-7: model 1-2, 2-3, tests 3-6, model 6-7 (360). review: the Skill result 7-8 (other), model 8-9,
    the agent wait 9-20 (linked: its file is read), model 20-21, and the agent's own 9-13 (model, subagent): 420."""
    d = _one(d, [
        *_alpha_head(),
        _at(_call("m1", _usage(inp=1)), 2),
        _at(_call("m2", _usage(inp=1), _tool("t1", "Bash", command="bats tests/x.bats")), 3),
        _at(_result("t1", "ok"), 6),
        _at(_skill("m3", "k1", "devagent:review", _usage(inp=1)), 7),
        _at(_result("k1", "Launching skill"), 8),
        _at(_call("m4", _usage(inp=1), _tool("a1", "Agent", description="reviewer")), 9),
        _at(_result("a1", "report"), 20),
        _at(_end("m5", _usage(inp=1)), 21),
    ])
    _subagent(d / "s.jsonl", "agent-r", "a1",
              [_at(_str("review"), 9), _at(_call("s1", _usage(out=1)), 11), _at(_end("s2", _usage(out=1)), 13)])
    return d


def _sf_handback_only(d):
    """redmr has no API call: a no-usage Skill call, then a hand-back 10 min later, then a typed ship."""
    return _one(d, [
        *_alpha_head(),
        _at(_call("m1", _usage(inp=1)), 2),
        _at(_skill("m2", "k1", "devagent:redmr"), 3),
        _at(_notify(), 13),
        _at({**_typed("ship", "Issue-4"), "origin": {"kind": "human"}}, 14),
        _at(_end("m3", _usage(inp=1)), 15),
    ])


def _sf_bg_handback(d):
    """A background bats in implement, a Skill move to review, then its hand-back (tests, review)."""
    return _one(d, [
        *_alpha_head(),
        _at(_sh("b1", "bats tests/x.bats", run_in_background=True), 2),
        _at(_result("b1", "Command running in background with ID: bz1"), 3),
        _at(_skill("m2", "k1", "devagent:review"), 4),
        _at(_result("k1", "Launching skill"), 5),
        _at(_end("m3"), 6),
        _at(_notify("b1"), 30),
    ])


STEP_FIXTURES = [_sf_two_steps, _sf_handback_only, _sf_bg_handback]


def test_replay_time_buckets_split_at_skill_step():
    records = [*_alpha_head(), _at(_call("m1", None), 2), _at(_skill("m2", "k1", "devagent:review"), 3),
               _at(_call("m3", None), 5)]
    tape = cr.scan(records, set(), cr.Timing(cr.TimeRules()))
    _, _, timed, _ = cr.replay(tape, set())
    assert [(p, s, a.busy) for p, s, a in timed if p == ALPHA] == [(ALPHA, "implement", 120), (ALPHA, "review", 120)]


def test_step_time_two_steps_and_subagent(tmp_path):
    times, steps = _step_times([_sf_two_steps(tmp_path / "s2")])
    st = steps[ALPHA]
    assert list(st) == ["implement", "review"]
    assert (st["implement"].busy, st["review"].busy) == (360, 420)
    assert _kinds(st["implement"]) == {("model", "main"): 180, ("tests", "main"): 180}
    assert _kinds(st["review"]) == {("other", "main"): 60, ("model", "main"): 120, ("model", "sub"): 240}
    assert sum(s.busy for s in st.values()) == times[ALPHA].busy == 780


def test_step_time_handback_only_step_gets_row(tmp_path):
    d = _sf_handback_only(tmp_path / "ho")
    times, steps = _step_times([d])
    rows, _ = cr.collect([d], None)
    assert steps[ALPHA]["redmr"].busy == 600
    assert _kinds(steps[ALPHA]["redmr"]) == {("other", "main"): 600}
    assert "redmr" not in rows[ALPHA]


def test_step_time_background_wait_lands_on_handback_step(tmp_path):
    _, steps = _step_times([_sf_bg_handback(tmp_path / "bg")])
    assert _kinds(steps[ALPHA]["implement"]) == {("model", "main"): 120, ("tests", "main"): 60}
    assert _kinds(steps[ALPHA]["review"]) == {("other", "main"): 60, ("model", "main"): 60, ("tests", "main"): 1440}


def test_step_times_and_kinds_add_up_on_time_fixtures(tmp_path):
    dirs = [_time_fixture(tmp_path / "timefix")] + [f(tmp_path / f.__name__) for f in KIND_FIXTURES + STEP_FIXTURES]
    for d in dirs:
        times, steps = _step_times([d])
        assert set(steps) == set(times), d.name
        for pair, acc in times.items():
            assert sum(s.busy for s in steps[pair].values()) == pytest.approx(acc.busy), (d.name, pair)
            for step, s in steps[pair].items():
                assert sum(s.kinds) == pytest.approx(s.busy), (d.name, pair, step)


# Task 5: output.

TIME_HEADER = ("  step                    busy h  main model h  sub model h  tests h  ci h  devagent h  git h"
               "  agents h  other h  M/busy h")


def _time_block(stdout, pair_label):
    """The per-step time table under a pair's cost line: its header and rows."""
    lines = stdout.splitlines()
    i = next(j for j, ln in enumerate(lines) if ln.startswith(pair_label + ": "))
    h = next(j for j in range(i, len(lines)) if lines[j] == TIME_HEADER)
    end = next((j for j in range(h, len(lines)) if not lines[j]), len(lines))
    return lines[h:end]


def test_cli_time_full_second_table(tmp_path):
    d = _sf_two_steps(tmp_path / "s2")
    run = _cli("--transcripts", d, "--time")
    assert run.returncode == 0, run.stderr
    lines = run.stdout.splitlines()
    block = _time_block(run.stdout, "alpha/Issue-4")
    # The block directly follows the cost table: no blank line between them.
    assert lines[lines.index(TIME_HEADER) - 1].startswith("  review ")
    rows = {ln.split()[0]: ln.split()[1:] for ln in block[1:]}
    assert list(rows) == ["implement", "review"]
    for step, cells in rows.items():
        busy, kinds = float(cells[0]), [float(c) for c in cells[1:9]]
        assert abs(sum(kinds) - busy) <= 0.08, (step, cells)
    # implement: 360 s busy, 180 model main, 180 tests; 2 tokens (m1, m2) over 0.1 h.
    assert block[1] == ("  implement                 0.10          0.05         0.00     0.05  0.00        0.00   0.00"
                        "      0.00     0.00      0.00")
    # review: 420 s; model main 120, model sub 240, other 60 (the Skill result); m3 (its usage follows the move) to m5.
    assert block[2].split() == ["review", "0.12", "0.03", "0.07", "0.00", "0.00", "0.00", "0.00", "0.00", "0.02", "0.00"]


def test_cli_time_cost_only_pair(tmp_path):
    d = _overhead_fixture(tmp_path)
    full = _cli("--transcripts", d, "--time")
    js = _cli("--transcripts", d, "--json", "--time")
    assert (full.returncode, js.returncode) == (0, 0), (full.stderr, js.stderr)
    for lbl, steps in (("(no project)/(no issue)", ["(no step)", "reap"]), ("alpha/Issue-4", ["draft", "reap"]),
                       ("beta/Issue-9", ["draft"])):
        block = _time_block(full.stdout, lbl)
        assert [ln.split()[0] if not ln.startswith("  (") else ln[2:].split("  ")[0] for ln in block[1:]] == steps
        for ln in block[1:]:
            assert ln.endswith("      0.00     0.00         -")
    for o in map(json.loads, _lines(js.stdout)):
        assert o["steps"] and all(st["agent_busy_s"] == 0 for st in o["steps"].values())
        assert sum(st["calls"] for st in o["steps"].values()) == o["calls"]


@pytest.mark.parametrize("seconds,cell", [(179, "-"), (180, "0.02")])
def test_cli_time_m_per_busy_dash_boundary(tmp_path, seconds, cell):
    # implement's only busy interval is the seconds between the dispatch result and m1: 1000 tokens / 0.05 h = 0.02.
    d = _one(tmp_path, [*_alpha_head(), _at(_end("m1", _usage(inp=1000)), 1 + seconds / 60)])
    run = _cli("--transcripts", d, "--time")
    assert run.returncode == 0, run.stderr
    row = _time_block(run.stdout, "alpha/Issue-4")[1].split()
    assert row[0] == "implement" and row[-1] == cell


ALPHA_KINDS = ("alpha/Issue-4 busy by kind: model 0.17h (main 0.15h, subagents 0.02h), tests 0.00h, ci 0.00h, "
               "devagent 0.00h, git 0.00h, agents 0.00h, other 0.03h")


def test_cli_time_summary_busy_by_kind_line(tmp_path):
    # _time_records: alpha model main 1-2, 5-6, 8-9, 10-11, 11-14, 16-17, 19-20 (540 s), the agent's 9-10 (60 s,
    # subagent), other 14-15 (an unnamed hand-back) and 15-16 (a peer message): 120 s.
    d = _time_fixture(tmp_path / "timefix")
    run = _cli("--transcripts", d, "--summary", "--time")
    assert run.returncode == 0, run.stderr
    out = run.stdout.splitlines()
    assert out[out.index(ALPHA_TIME) + 1] == ALPHA_KINDS
    assert not ALPHA_KINDS.startswith("alpha/Issue-4 time:")
    assert out[out.index(BETA_TIME) + 1].startswith("beta/Issue-5 busy by kind: model 0.03h (main 0.03h, ")
    assert " busy by kind: " not in _cli("--transcripts", d, "--time").stdout   # the full report has the table only


def test_cli_without_time_has_no_1167_output(tmp_path):
    d = _time_fixture(tmp_path / "timefix")
    for args in ((), ("--summary",), ("--json",)):
        run = _cli("--transcripts", d, *args)
        assert run.returncode == 0, run.stderr
        assert " busy by kind: " not in run.stdout and "busy h" not in run.stdout
        assert "busy_by_kind_s" not in run.stdout and '"steps"' not in run.stdout


# Task 6: documentation.

def test_docstring_states_the_kind_rules():
    doc = cr.__doc__
    for phrase in (*cr.KINDS, "heuristic", "first in table order", "result is written first",
                   "a devagent script path anywhere", "never guessed", "busy_by_kind_s"):
        assert phrase in doc, phrase


# --- Issue-1084: subagent transcripts read under a pair filter --------------

def _ts(pairs):
    """[_at(record, minute)] for (record, minute) pairs."""
    return [_at(r, m) for r, m in pairs]


def _pairs_store(root=None):
    """Four sessions in <root>/<cwd slug> (root: CLAUDE_CONFIG_DIR/projects); return that dir (#1084).

    S1 alpha/Issue-4 launches a1 (agent-a, 1.1M), which launches a5 (agent-n, 0.2M: nested, so alpha/Issue-4 too).
    S2 typed draft Issue-4, so (no project)/Issue-4, launches a2 (agent-b, 0.3M).
    S3 beta/Issue-4 launches a3 (agent-c, 0.4M); agent-e (0.5M) names toolUseId "nobody" (START).
    S4 alpha/Issue-5 launches a4 (agent-d, 0.6M); a typed pull alpha 4 moves the session to
    alpha/Issue-4 before a4's result, so that linked wait sits in an alpha/Issue-4 time bucket.
    """
    d = (root or Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects") / _cwd_slug()
    s1, s2, s3, s4 = (d / f"S{i}.jsonl" for i in (1, 2, 3, 4))
    _write(s1, _ts([
        *zip(_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"), (0, 1)),
        (_call("m1", _usage(inp=11), _tool("a1", "Agent", description="x")), 2),
        (_result("a1", "done"), 10), (_end("m2", _usage(inp=12)), 11),
    ]), mtime=1_000_000)
    _subagent(s1, "agent-a", "a1", _ts([
        (_str("go"), 2), (_call("sa1", _usage(inp=1_000_000), _tool("a5", "Agent", description="x")), 3),
        (_result("a5", "done"), 8), (_end("sa2", _usage(inp=100_000)), 9),
    ]))
    _subagent(s1, "agent-n", "a5", _ts([
        (_str("go"), 3), (_call("sn1", _usage(inp=150_000)), 5), (_end("sn2", _usage(inp=50_000)), 7),
    ]))
    _write(s2, _ts([
        (_typed("draft", "Issue-4"), 0), (_call("m3", _usage(inp=13), _tool("a2", "Agent", description="x")), 1),
        (_result("a2", "done"), 6), (_end("m4", _usage(inp=14)), 7),
    ]), mtime=2_000_000)
    _subagent(s2, "agent-b", "a2", _ts([(_str("go"), 1), (_end("sb1", _usage(inp=300_000)), 5)]))
    _write(s3, _ts([
        *zip(_dispatch("b3", "beta", "Issue-4", 9, "implement", "d3"), (0, 1)),
        (_call("m5", _usage(inp=15), _tool("a3", "Agent", description="x")), 2),
        (_result("a3", "done"), 6), (_end("m6", _usage(inp=17)), 7),
    ]), mtime=3_000_000)
    _subagent(s3, "agent-c", "a3", _ts([(_str("go"), 2), (_end("sc1", _usage(inp=400_000)), 5)]))
    _subagent(s3, "agent-e", "nobody", _ts([(_str("go"), 2), (_end("se1", _usage(inp=500_000)), 4)]))
    _write(s4, _ts([
        *zip(_dispatch("b4", "alpha", "Issue-5", 9, "implement", "d4"), (0, 1)),
        (_call("m7", _usage(inp=18), _tool("a4", "Agent", description="x")), 2),
        (_typed("pull", "alpha 4"), 3),
        (_result("a4", "done"), 13), (_end("m8", _usage(inp=19)), 14),
    ]), mtime=4_000_000)
    _subagent(s4, "agent-d", "a4", _ts([(_str("go"), 2), (_end("sd1", _usage(inp=600_000)), 12)]))
    return d


ALPHA4_BUSY_1084 = 540.0      # S1 main 180 + agent-a 120 + agent-n 240; the waits on a1, a5 and a4 are linked
SHAPES_1084 = {
    "pn": ("--project", "alpha", "--issue", "Issue-4"),
    "p": ("--project", "alpha"),
    "n": ("--issue", "Issue-4"),
    "ni": ("--issue", NI),
}
OPENED_1084 = {
    "pn": {"agent-a", "agent-b", "agent-n"},
    "p": {"agent-a", "agent-d", "agent-n"},
    "n": {"agent-a", "agent-b", "agent-c", "agent-n"},
    "ni": {"agent-a", "agent-c", "agent-e", "agent-n"},   # S1 and S3 hold an id main never launched: read whole
}
SUB_1084 = {   # the subagents figure each shape's pair lines report
    "pn": {"alpha/Issue-4": "1.3M", f"{NP}/Issue-4": "0.3M"},
    "p": {"alpha/Issue-4": "1.3M", "alpha/Issue-5": "0.6M"},
    "n": {"alpha/Issue-4": "1.3M", f"{NP}/Issue-4": "0.3M", "beta/Issue-4": "0.4M"},
    "ni": {f"{NP}/{NI}": "0.5M"},
}


def _main(*argv):
    """cr.main(argv) in-process: (rc, stdout, stderr)."""
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = cr.main([str(a) for a in argv])
    return rc, out.getvalue(), err.getvalue()


def _spy_open(monkeypatch):
    """Every path cost-report opens a .jsonl through (the only door: _open)."""
    opened, real = [], cr._open
    monkeypatch.setattr(cr, "_open", lambda p: (opened.append(Path(p)), real(p))[1])
    return opened


def _skipped_lines(stderr, name=""):
    """stderr's `cost-report: skipped` lines that mention name."""
    return [ln for ln in stderr.splitlines() if ln.startswith("cost-report: skipped ") and name in ln]


def _agent_names(paths):
    return {cr.session_key(p) for p in paths if p.name.startswith("agent-")}


def _line(stdout, head):
    return next(ln for ln in stdout.splitlines() if ln.startswith(head))


def _busy(stdout, pair):
    return next(o["agent_busy_s"] for o in map(json.loads, _lines(stdout)) if (o["project"], o["issue"]) == pair)


@pytest.mark.parametrize("shape", list(SHAPES_1084))
def test_filtered_run_opens_only_printed_subagents(monkeypatch, shape):
    d = _pairs_store()
    opened = _spy_open(monkeypatch)
    rc, out, err = _main("--transcripts", d, *SHAPES_1084[shape], "--summary", "--time")
    assert rc == 0, err
    assert _agent_names(opened) == OPENED_1084[shape]
    for head, sub in SUB_1084[shape].items():
        assert _line(out, head + ": ").endswith(f"subagents {sub})")
    if shape != "ni":
        _, every, _ = _main("--transcripts", d, "--summary", "--time")
        assert _line(out, "alpha/Issue-4 time:") == _line(every, "alpha/Issue-4 time:")
        _, js, _ = _main("--transcripts", d, *SHAPES_1084[shape], "--json", "--time")
        assert _busy(js, ("alpha", "Issue-4")) == ALPHA4_BUSY_1084


def test_unopenable_subagent_of_another_pair_prints_no_skipped_line():
    d = _pairs_store()
    x = d / "S3" / "subagents" / "agent-x.jsonl"
    x.mkdir(parents=True)
    x.with_suffix(".meta.json").write_text(json.dumps({"toolUseId": "a3"}), encoding="utf-8")   # beta/Issue-4
    run = _cli("--project", "alpha", "--issue", "Issue-4", "--summary")
    assert run.returncode == 0, run.stderr
    assert not _skipped_lines(run.stderr, "agent-x")
    control = _cli("--all-dirs", "--summary")
    assert len(_skipped_lines(control.stderr, "agent-x")) == 1


@pytest.mark.parametrize("shape", [(), SHAPES_1084["pn"]], ids=["unfiltered", "pn"])
def test_unhashable_launch_id_does_not_sink_a_report(shape):
    """A .meta.json whose toolUseId is not a string is treated as having none (base raised TypeError on a list)."""
    d = _pairs_store()
    _subagent(d / "S3.jsonl", "agent-y", ["not", "an", "id"], [_call("y1", _usage(inp=1))])
    rc, out, err = _main("--transcripts", d, *shape, "--summary")
    assert rc == 0, err
    assert _line(out, "alpha/Issue-4: ")


def test_file_launched_only_in_another_session_is_read(tmp_path):
    """The second read reason: B launches a1 under a printed pair but holds no agent file; A never launches a1
    and holds the only file, which its own tape charges to START. It is read (here: tried, and reported
    unreadable, as base does) because a read session launched its id under a printed pair."""
    d = tmp_path / "d"
    _write(d / "B.jsonl", [*_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
                           _call("m1", _usage(inp=11), _tool("a1", "Agent", description="x"))], mtime=2_000_000)
    _write(d / "A.jsonl", [_call("m2", _usage(inp=2))], mtime=1_000_000)
    (d / "A" / "subagents" / "agent-q.jsonl").mkdir(parents=True)
    (d / "A" / "subagents" / "agent-q.meta.json").write_text(json.dumps({"toolUseId": "a1"}), encoding="utf-8")
    rc, _, err = _main("--transcripts", d, *SHAPES_1084["pn"], "--summary")
    assert rc == 0, err
    assert len(_skipped_lines(err, "agent-q")) == 1


def test_accepted_divergence_subagent_id_in_a_later_main_file(tmp_path):
    """Accepted divergence (the first stated condition): a message id in an earlier session's subagent file and
    a later session's main file. Inline reads let the subagent file claim it; deferred reads give it to the
    later main file. Pinned so a change that widens or narrows the divergence fails here."""
    d = tmp_path / "d"
    _write(d / "A.jsonl", [*_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
                           _call("m1", _usage(inp=11), _tool("a1", "Agent", description="x")),
                           _result("a1", "done")], mtime=1_000_000)
    _subagent(d / "A.jsonl", "agent-a", "a1", [_call("X", _usage(inp=1_000_000))])
    _write(d / "B.jsonl", [*_dispatch("b2", "alpha", "Issue-4", 9, "implement", "d2"),
                           _call("X", _usage(inp=1_000_000))], mtime=2_000_000)
    _, every, _ = _main("--transcripts", d, "--summary")
    _, pn, _ = _main("--transcripts", d, *SHAPES_1084["pn"], "--summary")
    assert "1 calls, peak context 0K (main 0.0M, subagents 1.0M)" in _line(every, "alpha/Issue-4: ")
    assert "2 calls, peak context 1000K (main 1.0M, subagents 0.0M)" in _line(pn, "alpha/Issue-4: ")


def test_accepted_divergence_subagent_files_of_two_pairs_share_an_id(tmp_path):
    """Accepted divergence (the second stated condition): one session chains Issue-4 and Issue-5, and Issue-5's
    agent file repeats a message id of Issue-4's. Under --issue Issue-5, Issue-4's file is not read, so
    Issue-5's file keeps the id. Pinned so a change that widens or narrows the divergence fails here."""
    d = tmp_path / "d"
    _write(d / "A.jsonl", [*_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"),
                           _call("m1", _usage(inp=11), _tool("a1", "Agent", description="x")), _result("a1", "done"),
                           *_dispatch("b2", "alpha", "Issue-5", 9, "implement", "d2"),
                           _call("m2", _usage(inp=12), _tool("a2", "Agent", description="x")), _result("a2", "done")],
           mtime=1_000_000)
    _subagent(d / "A.jsonl", "agent-a", "a1", [_call("x1", _usage(inp=1_000_000))])
    _subagent(d / "A.jsonl", "agent-b", "a2", [_call("x1", _usage(inp=1_000_000)), _call("x2", _usage(inp=200_000))])
    _, every, _ = _main("--transcripts", d, "--summary")
    _, five, _ = _main("--transcripts", d, "--project", "alpha", "--issue", "Issue-5", "--summary")
    assert "(main 0.0M, subagents 0.2M)" in _line(every, "alpha/Issue-5: ")
    assert "(main 0.0M, subagents 1.2M)" in _line(five, "alpha/Issue-5: ")


def test_skipped_unreadable_subagent_counts_as_present_for_waits():
    """The presence rule's one divergence: a skipped file is never read, so its launch counts as having one."""
    d = _pairs_store()
    sub = d / "S4" / "subagents" / "agent-d.jsonl"
    sub.unlink()
    sub.mkdir()
    _, pn, _ = _main("--transcripts", d, *SHAPES_1084["pn"], "--json", "--time")
    _, every, _ = _main("--transcripts", d, "--json", "--time")
    assert _busy(pn, ("alpha", "Issue-4")) == ALPHA4_BUSY_1084
    assert _busy(every, ("alpha", "Issue-4")) - ALPHA4_BUSY_1084 == 600.0    # a4's wait, minutes 3-13


def _time_draft(t):
    d = _time_fixture(t / "timefix")
    _draft_session(d)
    return d


def _wf(t, **kw):
    _workflow_session(t / "wf", **kw)
    return t / "wf"


def _jsonl(path):
    return [json.loads(ln) for ln in path.read_text(encoding="utf-8").splitlines() if ln]


def _copies_store(t, meta=True):
    """Test 7's stores: the live _pairs_store, and an archive holding an older S1 cut before a1's launch
    (its own tape charges its copy of agent-a to START), with or without agent-a's .meta.json."""
    live = _pairs_store()
    a = t / "archive" / "h1" / live.name
    _gz(a / "S1.jsonl.gz", _jsonl(live / "S1.jsonl")[:2], members=1, mtime=500_000)
    sub = live / "S1" / "subagents"
    _gz(a / "S1" / "subagents" / "agent-a.jsonl.gz", _jsonl(sub / "agent-a.jsonl"), members=1)
    if meta:
        (a / "S1" / "subagents" / "agent-a.meta.json").write_bytes((sub / "agent-a.meta.json").read_bytes())
    return live, t / "archive"


def _copies_argv(t, meta=True):
    live, arch = _copies_store(t, meta)
    return ["--transcripts", live, "--archive", arch]


def _nested_store(t):
    """The third-level chain, beside a beta/Issue-5 session with an agent of its own."""
    d = _nested_chain(t / "nested", third=True)
    _write(d / "b.jsonl", _ts([
        *zip(_dispatch("b5", "beta", "Issue-5", 9, "implement", "d5"), (0, 1)),
        (_call("bm1", _usage(inp=5), _tool("ba1", "Agent", description="x")), 2), (_result("ba1", "done"), 6),
    ]))
    _subagent(d / "b.jsonl", "agent-ba", "ba1", _ts([(_str("go"), 2), (_end("bs1", _usage(inp=7000)), 5)]))
    return d


# Test 4's fixtures as cost-report source arguments; _kf_nested is left out (no usage, no row).
GRID_FIXTURES = {
    "session": lambda t: ["--transcripts", _session(t)],
    "single": lambda t: ["--transcripts", _single_project_fixture(t)],
    "ac1": lambda t: ["--transcripts", _ac1_fixture(t)],
    "time-draft": lambda t: ["--transcripts", _time_draft(t)],
    "workflow-live": lambda t: ["--transcripts", _wf(t, gz=False, stamp=True)],
    "workflow-gz": lambda t: ["--transcripts", _wf(t, gz=True, stamp=True)],
    "workflow-unmatched": lambda t: ["--transcripts", _wf(t, gz=False, run_id="wf_00000000-000", stamp=True)],
    "overhead": lambda t: ["--transcripts", _overhead_fixture(t)],
    "pairs": lambda t: ["--transcripts", _pairs_store()],
    "copies-same-id": lambda t: _copies_argv(t),
    "copies-no-meta": lambda t: _copies_argv(t, False),
    "nested": lambda t: ["--transcripts", _nested_store(t)],
}


def _grid_argvs(src):
    """Test 4's grid, derived: for each pair the unfiltered --json run prints, the shapes
    --project P --issue N, --project P and --issue N x {--summary, --json, full} x {plain, --time}."""
    rc, out, err = _main(*src, "--json")
    assert rc == 0, err
    argvs = []
    for o in map(json.loads, _lines(out)):
        p, n = o["project"], o["issue"]
        for shape in (("--project", p, "--issue", n), ("--project", p), ("--issue", n)):
            for mode in (("--summary",), ("--json",), ()):
                for t in ((), ("--time",)):
                    argv = [*map(str, src), *shape, *mode, *t]
                    if argv not in argvs:
                        argvs.append(argv)
    return argvs


def _verdict(run):
    """What AC2 binds: return code, stdout, and the hint / no-calls stderr lines."""
    rc, out, err = run
    return rc, out, [ln for ln in err.splitlines() if "hint:" in ln or "no calls attributed" in ln]


@pytest.mark.parametrize("fixture", list(GRID_FIXTURES))
def test_filtered_output_matches_inline_read(tmp_path, monkeypatch, fixture):
    """Every filtered shape prints what today's inline read prints (the oracle: scan_session without defer)."""
    src = GRID_FIXTURES[fixture](tmp_path)
    cases = _grid_argvs(src)
    real = cr.scan_session

    def inline(*a, defer=False, **k):
        return real(*a, **k)

    bad = []
    for argv in cases:
        monkeypatch.setattr(cr, "scan_session", real)
        got = _verdict(_main(*argv))
        monkeypatch.setattr(cr, "scan_session", inline)
        want = _verdict(_main(*argv))
        if got != want or not got[1].strip():
            bad.append((argv, got, want))
    assert cases and not bad


def test_filtered_grid_skips_files(tmp_path, monkeypatch):
    """Test 4's equivalence is not vacuous: every _pairs_store case opens fewer agent files than it lists."""
    src = GRID_FIXTURES["pairs"](tmp_path)
    listed = _agent_names(src[1].rglob("agent-*.jsonl*"))
    cases = _grid_argvs(src)
    opened = _spy_open(monkeypatch)
    for argv in cases:
        opened.clear()
        _main(*argv)
        assert len(_agent_names(opened)) < len(listed), argv


def _src_dirs(src):
    """(dirs, hosts) a source argument list reads, as main builds them."""
    dirs, hosts = [], {}
    for flag, value in zip(src[::2], src[1::2]):
        if flag == "--transcripts":
            dirs.append(Path(value))
        else:
            adirs = cr.archive_dirs(Path(value))
            dirs += adirs
            hosts.update({d: d.parent.name for d in adirs})
    return dirs, hosts


def _collect_full(dirs, hosts, issue=None, **kw):
    times, step_times, sources = {}, {}, {}
    rules = cr.TimeRules()
    rows, sessions = cr.collect(dirs, issue, hosts=hosts, sources=sources, timing=rules, times=times,
                                step_times=step_times, **kw)
    return rows, sessions, sources, times, rules, step_times   # pair_objects' argument order


@pytest.mark.parametrize("fixture", list(GRID_FIXTURES))
def test_deferred_read_alone_changes_nothing(tmp_path, monkeypatch, fixture):
    dirs, hosts = _src_dirs(GRID_FIXTURES[fixture](tmp_path))
    a = _collect_full(dirs, hosts)
    opened = _spy_open(monkeypatch)
    b = _collect_full(dirs, hosts, printed=lambda p: True)
    # printed alone defers: every session file is opened before any subagent file.
    kinds = [p.name.startswith("agent-") for p in opened]
    assert kinds == sorted(kinds)
    assert json.dumps(cr.pair_objects(*b)) == json.dumps(cr.pair_objects(*a))
    assert list(b[0]) == list(a[0])
    assert dict(b[1]) == dict(a[1]) and b[2] == a[2]
    if fixture == "pairs":
        target = ("alpha", "Issue-4")
        rows, _, sources, times, _, step_times = _collect_full(dirs, hosts, "Issue-4", printed=lambda p: p == target)
        assert set(rows) == set(times) == set(step_times) == {target}
        assert set(sources) == {target}


def _archive_copy(src, archive, host="h1"):
    """gzip every .jsonl under src into <archive>/<host>/<src name>/, other files copied as they are."""
    for p in src.rglob("*"):
        if p.is_file():
            dst = archive / host / src.name / p.relative_to(src)
            if p.name.endswith(".jsonl"):
                _gz(dst.with_name(p.name + ".gz"), _jsonl(p), members=1)
            else:
                dst.parent.mkdir(parents=True, exist_ok=True)
                dst.write_bytes(p.read_bytes())


@pytest.mark.parametrize("mode", ["--all-dirs", "--transcripts", "--archive", "--archive --all-dirs",
                                  "--transcripts --archive"])
def test_unfiltered_runs_open_every_subagent(tmp_path, monkeypatch, mode):
    d = _pairs_store()
    wf = _wf(d.parent, gz=False)                   # a workflow agent under subagents/workflows/<run>/
    arch = tmp_path / "archive"
    _archive_copy(d, arch)
    args, read = [], []
    for flag in mode.split():
        if flag == "--all-dirs":
            args, read = args + [flag], read + [d, wf]
        elif flag == "--transcripts":
            args, read = args + [flag, d, flag, wf], read + [d, wf]
        else:
            args, read = args + [flag, arch], read + [arch]
    opened = _spy_open(monkeypatch)
    rc, _, err = _main(*args, "--summary")
    assert rc == 0, err
    listed = {p.resolve() for r in read for p in r.rglob("agent-*.jsonl*")}
    assert len(listed) >= 6 and listed <= {p.resolve() for p in opened}


@pytest.mark.parametrize("meta", [True, False], ids=["same-id", "no-meta"])
def test_copies_of_a_subagent_load_together(tmp_path, monkeypatch, meta):
    live, arch = _copies_store(tmp_path, meta)
    src = ("--transcripts", live, "--archive", arch)
    opened = _spy_open(monkeypatch)
    rc, out, err = _main(*src, *SHAPES_1084["pn"], "--summary", "--time")
    assert rc == 0, err
    assert sorted(p.name for p in opened if cr.session_key(p) == "agent-a") == ["agent-a.jsonl", "agent-a.jsonl.gz"]
    _, every, _ = _main(*src, "--summary", "--time")
    for head in ("alpha/Issue-4", f"{NP}/Issue-4"):
        assert _line(out, head + ":") == _line(every, head + ":")
        assert _line(out, head + " time:") == _line(every, head + " time:")


ALL_1084 = {"agent-a", "agent-b", "agent-c", "agent-d", "agent-e", "agent-n"}


def test_overhead_reads_every_subagent(monkeypatch):
    d = _pairs_store()
    opened = _spy_open(monkeypatch)
    _main("--transcripts", d, "--overhead", "--project", "alpha")
    assert _agent_names(opened) == ALL_1084


def test_overhead_collect_ignores_printed(monkeypatch):
    d = _pairs_store()
    plain: dict = {}
    cr.collect([d], "Issue-4", "alpha", overhead=plain)
    opened = _spy_open(monkeypatch)
    ov: dict = {}
    cr.collect([d], "Issue-4", "alpha", overhead=ov, printed=lambda p: False)
    assert _agent_names(opened) == ALL_1084
    assert _ov(ov) == _ov(plain)


def test_since_and_pair_filter_compose(tmp_path, monkeypatch):
    X, Y, Z = dirs = _since_store(tmp_path / "since")
    opened = _spy_open(monkeypatch)
    u: list = []
    cr.collect(dirs, "Issue-4", "alpha", written_since=CUT, unread=u)
    names = _agent_names(opened)
    assert "agent-o" not in names                          # a wholly old session: never opened, as before
    assert "agent-p" not in names and "agent-q" not in names   # read sessions, another pair (gamma/Issue-9)
    assert "agent-x" in names                              # X/S launches it under alpha/Issue-4
    assert set(u) == {Z / "O.jsonl", Z / "R.jsonl.gz", Z / "F.jsonl"}


def test_nested_agent_is_read_under_a_filter(tmp_path, monkeypatch):
    """agent-n's launch is known only once agent-a, which made it, is read (#1053)."""
    d = _kf_nested(tmp_path / "k")
    opened = _spy_open(monkeypatch)
    t: dict = {}
    cr.collect([d], "Issue-4", "alpha", timing=cr.TimeRules(), times=t)
    assert _agent_names(opened) == {"agent-a", "agent-n"}
    assert t[("alpha", "Issue-4")].busy == 1860


def test_copies_of_one_launch_under_two_sessions_load_together(monkeypatch):
    """Final review: B launches a1 under beta/Issue-4; a later session A holds a copy of agent-q (the same
    launch id and message) but never launches a1, so its own tape charges the copy to START. Under a
    START-printing filter, A's copy alone must not be read: B's copy claims x1 first, as inline reads do."""
    d = Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects" / _cwd_slug()
    _write(d / "B.jsonl", [*_dispatch("b1", "beta", "Issue-4", 9, "implement", "d1"),
                           _call("m1", _usage(inp=1), _tool("a1", "Agent", description="x"))], mtime=1_000_000)
    _write(d / "A.jsonl", [_call("m2", _usage(inp=2))], mtime=2_000_000)
    for s in ("B", "A"):
        _subagent(d / f"{s}.jsonl", "agent-q", "a1", [_call("x1", _usage(inp=1_000_000))])
    opened = _spy_open(monkeypatch)
    rc, out, err = _main("--transcripts", d, "--issue", NI, "--summary")
    assert rc == 0, err
    assert sorted(str(p.relative_to(d)) for p in opened if p.name == "agent-q.jsonl") == [
        str(Path("A/subagents/agent-q.jsonl")), str(Path("B/subagents/agent-q.jsonl"))]
    _, every, _ = _main("--transcripts", d, "--summary")
    assert _line(out, f"{NP}/{NI}:") == _line(every, f"{NP}/{NI}:")
    assert _line(out, f"{NP}/{NI}:").endswith("subagents 0.0M)")


# --- Issue-1053: an agent launched by an agent ------------------------------

def _nested_chain(d, a_id="a1", third=False):
    """Main launches a1 at alpha/Issue-4 implement, then moves to quality; A (toolUseId a_id) launches a2; B, with
    third, launches a3, which is C. Costs: A 11, B 300, C 1000. B is silent for 24 minutes, over idle_gap, so its
    own time, A's wait on it and the sum of both are three different figures. The files are named so that each agent
    is read before its launcher: one pass in read order does not place them all."""
    d.mkdir(parents=True, exist_ok=True)
    s = d / "s.jsonl"
    _write(s, _alpha_head() + _ts([
        (_agent("c1", "a1"), 2), (_result("a1", "done"), 32),
        *zip(_dispatch("b2", "alpha", "Issue-4", 10, "quality", "d2"), (33, 34)),
        (_call("c2", _usage(inp=1)), 35),
    ]))
    _subagent(s, "agent-c", a_id, _ts([
        (_str("go"), 2), (_agent("s1", "a2", 10), 3), (_result("a2", "done"), 31), (_end("s2", _usage(inp=1)), 32)]))
    if third:
        _subagent(s, "agent-b", "a2", _ts([
            (_str("go"), 3), (_agent("n1", "a3", 100), 7), (_result("a3", "done"), 30),
            (_end("n2", _usage(inp=200)), 31)]))
        _subagent(s, "agent-a", "a3", _ts([(_str("go"), 8), (_end("k1", _usage(inp=1000)), 10)]))
    else:
        _subagent(s, "agent-b", "a2", _ts([
            (_str("go"), 3), (_call("n1", _usage(inp=100)), 7), (_end("n2", _usage(inp=200)), 31)]))
    return d


def _subs(rows):
    """{pair: {step: subagent cost}}, the zero ones left out."""
    return {p: got for p, steps in rows.items() if (got := {k: r.sub for k, r in steps.items() if r.sub})}


def _step_busy(steps, pair):
    return {k: st.busy for k, st in steps[pair].items()}


def test_nested_agent_charged_to_its_launchers_pair_and_step(tmp_path):
    d = _nested_chain(tmp_path / "n")
    rows, _ = cr.collect([d], None)
    assert _subs(rows) == {ALPHA: {"implement": 311}}
    assert (NP, NI) not in rows
    times, steps = _step_times([d])
    # implement: main 1-2 and 32-34 (180), A 2-3 and 31-32 (120), B 3-7 (240). quality: main 34-35.
    assert _step_busy(steps, ALPHA) == {"implement": 540, "quality": 60}
    assert times[ALPHA].busy == 600
    assert times[(NP, NI)].busy == 60      # the dispatch wait 0-1


def test_third_level_agent_is_charged_the_same_way(tmp_path):
    d = _nested_chain(tmp_path / "n", third=True)
    rows, _ = cr.collect([d], None)
    assert _subs(rows) == {ALPHA: {"implement": 1311}}
    times, steps = _step_times([d])
    # As above, with B 3-7 and 30-31 (300) and C 8-10 (120).
    assert _step_busy(steps, ALPHA) == {"implement": 720, "quality": 60}
    assert times[(NP, NI)].busy == 60


def test_unmatched_launch_id_stays_in_start(tmp_path):
    """No read transcript launched A, so A and all it launched are START's; their waits are still not counted twice."""
    d = _nested_chain(tmp_path / "n", a_id="zz", third=True)
    rows, _ = cr.collect([d], None)
    assert _subs(rows) == {(NP, NI): {cr.NO_STEP: 1311}}
    times = _times([d])
    assert times[(NP, NI)].busy == 600     # the dispatch wait 60, A 120, B 300, C 120
    assert times[ALPHA].busy == 2040       # main 240 and its 30-minute wait on a1, which has no file


@pytest.mark.parametrize("agents", [(("x", "y"), ("y", "x")), (("x", "x"),)], ids=["pair", "self"])
def test_launch_id_cycle_ends_in_start(tmp_path, agents):
    """Agents that only launch each other: no launcher outside the cycle, so no pair. Green before #1053 too."""
    d = _one(tmp_path, _pair_records("alpha", "Issue-4", "c1", inp=1))
    for n, (own, launches) in enumerate(agents):
        _subagent(d / "s.jsonl", f"agent-{n}", own, [_agent(f"m{n}", launches, 10)])
    rows, _ = cr.collect([d], None)
    assert _subs(rows) == {(NP, NI): {cr.NO_STEP: 10 * len(agents)}}


def test_launch_id_cycle_reached_from_main_terminates(tmp_path):
    d = _one(tmp_path, [*_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"), _agent("c1", "a1", 1)])
    _subagent(d / "s.jsonl", "agent-a", "a1", [_agent("m1", "a2", 10)])
    _subagent(d / "s.jsonl", "agent-b", "a2", [_agent("m2", "a1", 20)])
    rows, _ = cr.collect([d], None)
    assert _subs(rows) == {ALPHA: {"implement": 30}}


@pytest.mark.parametrize("main_launches", [False, True])
def test_shared_launch_id_accepted_divergence(tmp_path, main_launches):
    """Accepted divergence (collect()'s third stated condition): A under Issue-4 and B under Issue-5 both launch id
    x. An unfiltered run charges x's agent to A, the first read; under --issue Issue-5, A is not read, so B gets it.
    When main itself launches x, under Issue-4, main's launch wins in both runs. Pinned so a change to either fails here."""
    five = ("alpha", "Issue-5")
    d = _one(tmp_path, [
        *_dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1"), _agent("c1", "a1", 1), _result("a1", "done"),
        *([_agent("c3", "x", 1)] if main_launches else []),
        *_dispatch("b2", "alpha", "Issue-5", 9, "implement", "d2"), _agent("c2", "a2", 1), _result("a2", "done"),
    ])
    _subagent(d / "s.jsonl", "agent-a", "a1", [_agent("m1", "x", 10)])
    _subagent(d / "s.jsonl", "agent-b", "a2", [_agent("m2", "x", 20)])
    _subagent(d / "s.jsonl", "agent-c", "x", [_call("m3", _usage(inp=100))])
    every, _ = cr.collect([d], None)
    only, _ = cr.collect([d], "Issue-5")
    assert _subs(every) == {ALPHA: {"implement": 110}, five: {"implement": 20}}
    assert _subs(only) == {five: {"implement": 20 if main_launches else 120}}


def test_nested_workflow_agent_stays_in_start(tmp_path):
    """A documented limit: run ids are read from main only, so the agents of a Workflow that a subagent launched
    are START's, and the subagent's wait on it is busy beside their own time."""
    d = _one(tmp_path, _alpha_head() + _ts([(_agent("c1", "a1"), 2), (_result("a1", "done"), 32)]))
    _subagent(d / "s.jsonl", "agent-a", "a1", _ts([
        (_str("go"), 2), (_call("s1", _usage(inp=10), _tool("w1", "Workflow", script="x")), 3),
        (_result("w1", f"Workflow started.\nRun ID: {WF}\nTask: t1"), 31), (_end("s2", _usage(inp=1)), 32)]))
    wdir = d / "s" / "subagents" / "workflows" / WF
    _write(wdir / "agent-w.jsonl", _ts([(_str("go"), 4), (_end("w-1", _usage(inp=100)), 6)]))
    (wdir / "agent-w.meta.json").write_text(json.dumps({"agentType": "general-purpose"}), encoding="utf-8")
    rows, _ = cr.collect([d], None)
    assert _subs(rows) == {ALPHA: {"implement": 11}, (NP, NI): {cr.NO_STEP: 100}}
    times = _times([d])
    assert times[ALPHA].busy == 60 + 1800          # main 1-2; A 2-32, its 28-minute wait included
    assert times[(NP, NI)].busy == 60 + 120        # the dispatch wait 0-1; the Workflow's agent 4-6


def test_unreadable_subagent_is_tried_once_under_a_filter():
    """The filtered read repeats in rounds; a file that cannot be opened is tried in one of them only."""
    d = _pairs_store()
    sub = d / "S1" / "subagents" / "agent-n.jsonl"
    sub.unlink()
    sub.mkdir()
    rc, pn, err = _main("--transcripts", d, *SHAPES_1084["pn"], "--json", "--time")
    assert rc == 0, err
    assert len(_skipped_lines(err, "agent-n")) == 1
    _, every, _ = _main("--transcripts", d, "--json", "--time")
    # It was tried and failed, so it is not "present": agent-a's wait on it (300) is busy, agent-n's own 240 is gone.
    assert _busy(pn, ALPHA) == _busy(every, ALPHA) == ALPHA4_BUSY_1084 - 240 + 300


def test_overhead_sums_to_start_with_nested_agents():
    d = _pairs_store()
    rows, _, ov = _collect_ov(d)
    start = rows[(NP, NI)].values()
    placed = [row for o in ov.values() for row in o.steps.values()]
    assert sum(r.main for r in placed) == sum(r.main for r in start)
    assert sum(r.sub for r in placed) == sum(r.sub for r in start) == 500_000     # agent-e; agent-n is alpha's


def test_docstring_states_the_nesting_rule():
    doc = " ".join(cr.__doc__.split())
    assert "to any depth" in doc and "a Workflow that a subagent launched" in doc
    assert "wait on a Workflow it launched stays busy" in doc


# --- Issue-1343: busy and waiting spans per pair and host ---------------------
# Spans are read as seconds from T0; every expected one is a hand literal (minutes x 60). A test that expects no
# wait for one gap holds a wait for another, so it cannot pass on an engine that records none.

BETA = ("beta", "Issue-5")
PULL_BETA = {**_typed("pull", "beta origin 5"), "origin": {"kind": "human"}}


def _ask(mid, *tids, tool="AskUserQuestion"):
    return _call(mid, None, *(_tool(t, tool) for t in tids))


def _spans_raw(dirs, **kw):
    """collect()'s spans, unjoined: {pair: {host: (busy, waiting)}} in seconds from T0."""
    out, t0 = {}, T0.timestamp()
    cr.collect(list(dirs), kw.pop("issue", None), timing=cr.TimeRules(), spans=out, **kw)
    return {pair: {h: tuple([(round(s - t0, 3), round(e - t0, 3)) for s, e in side] for side in sides)
                   for h, sides in by_host.items()} for pair, by_host in out.items()}


def _spans(dirs, **kw):
    """_spans_raw, joined."""
    return {pair: {h: tuple(cr.joined(side) for side in sides) for h, sides in by_host.items()}
            for pair, by_host in _spans_raw(dirs, **kw).items()}


def _bw(tmp_path, records, name="w"):
    """(busy, waiting) of one unassigned live session."""
    return _spans([_one(tmp_path, records, name=name)]).get((NP, NI), {}).get("local", ([], []))


def test_joined_is_the_union():
    assert cr.joined([(5, 7), (0, 2), (2, 3), (6, 6.5), (9, 10)]) == [(0, 3), (5, 7), (9, 10)]
    assert cr.joined([]) == []


def test_wait_turn_answered_after_ten_minutes(tmp_path):
    assert _bw(tmp_path, [_at(_end("e1"), 0), _at(_human("yes"), 10)]) == ([], [(0, 600)])
    assert _bw(tmp_path, [_at(_end("e1"), 0), _at(_str("yes"), 10)], "b") == ([], [(0, 600)])   # the fallback kind


@pytest.mark.parametrize("gap", [120, 179.999])
def test_wait_under_three_minutes_left_out(tmp_path, gap):
    recs = [_at(_end("e1"), 0), _at(_human("yes"), gap / 60), _at(_end("e2"), 4), _at(_human("and"), 14)]
    assert _bw(tmp_path, recs)[1] == [(240, 840)]


def test_wait_of_exactly_three_minutes_is_kept(tmp_path):
    recs = [_at(_end("e1"), 0.334 / 60), _at(_human("yes"), 180.334 / 60)]
    assert _bw(tmp_path, recs)[1] == [(0.334, 180.334)]


@pytest.mark.parametrize("tool", ["AskUserQuestion", "ExitPlanMode"])
def test_wait_question_tool(tmp_path, tool):
    assert _bw(tmp_path, [_at(_ask("c1", "q1", tool=tool), 0), _at(_result("q1", "a"), 10)]) == ([], [(0, 600)])


def test_wait_permission_prompt(tmp_path):
    assert _bw(tmp_path, [_at(_bash("c1", "t1"), 0), _at(_perm("t1", "user_temporary"), 10)]) == ([], [(0, 600)])
    # A decision the operator did not make is the tool's own run.
    recs = [_at(_bash("c1", "t1"), 0), _at(_perm("t1", "config"), 10), _at(_end("e1"), 11), _at(_human("ok"), 21)]
    assert _bw(tmp_path, recs, "b") == ([(0, 660)], [(660, 1260)])
    # Nor is a "don't ask again" approval an operator event: its gap stays the tool's run.
    recs = [_at(_bash("c1", "t1"), 0), _at(_perm("t1", "user_permanent"), 20), _at(_end("e1"), 21), _at(_human("ok"), 31)]
    assert _bw(tmp_path, recs, "c") == ([(0, 1260)], [(1260, 1860)])


def test_wait_open_across_a_parallel_result(tmp_path):
    ask = _call("c1", None, _tool("t1", "Bash", command="x"), _tool("q1", "AskUserQuestion"))
    recs = [_at(ask, 0), _at(_result("t1", "ok"), 5), _at(_result("q1", "a"), 20)]
    assert _bw(tmp_path, recs) == ([(0, 300)], [(0, 1200)])
    # Another tool's prompt may have appeared only when the first call ended: its wait starts there.
    two = _call("c1", None, _tool("t1", "Bash", command="x"), _tool("t2", "Bash", command="y"))
    recs = [_at(two, 0), _at(_result("t1", "ok"), 5), _at(_perm("t2", "user_temporary"), 20)]
    assert _bw(tmp_path, recs, "b") == ([(0, 300)], [(300, 1200)])


def test_wait_typed_input_ends_an_open_question(tmp_path):
    recs = [_at(_ask("c1", "q1"), 0), _at(INTERRUPT, 10), _at(_result("q1", "a"), 60)]
    assert _bw(tmp_path, recs) == ([], [(0, 600)])
    # What cost-report counts for the late answer does not change.
    acc = _timed(tmp_path, recs, name="b")
    assert (acc.operator, acc.events, acc.returns, acc.fallback) == (0, 2, 1, 1)
    # The message after an interrupt is no wait; the next turn's is.
    recs = [_at(_ask("c1", "q1"), 0), _at(INTERRUPT, 10), _at(_human("instead"), 30), _at(_end("e1"), 31),
            _at(_human("ok"), 41)]
    assert _bw(tmp_path, recs, "c")[1] == [(0, 600), (1860, 2460)]


def test_wait_answered_question_is_no_longer_open(tmp_path):
    recs = [_at(_ask("c1", "q1"), 0), _at(_result("q1", "a"), 1), _at(_bash("c2", "t1"), 2), _at(_human("also"), 40),
            _at(_end("e1"), 41), _at(_human("ok"), 51)]
    assert _bw(tmp_path, recs)[1] == [(2460, 3060)]


def test_wait_starts_at_the_ended_turn_not_an_older_question(tmp_path):
    recs = [_at(_ask("c1", "q1"), 0), _at(_end("e1"), 1), _at(_human("ok"), 11)]
    assert _bw(tmp_path, recs)[1] == [(60, 660)]


def test_wait_after_a_command_no_turn_answers(tmp_path):
    compact = "<command-name>/compact</command-name>\n<command-args></command-args>"
    recs = [_at(_end("e1"), 0), _at(_human(compact), 5), _at(_human("ok"), 1500), _at(_end("e2"), 1501),
            _at(_human("and"), 1511)]
    assert _bw(tmp_path, recs)[1] == [(0, 300), (90060, 90660)]


def test_wait_two_questions_answered_in_turn(tmp_path):
    def recs(a, b):
        return [_at(_ask("c1", "q1", "q2"), 0), _at(_result("q1", "a"), a), _at(_result("q2", "b"), b),
                _at(_end("e1"), b + 1), _at(_human("ok"), b + 11)]
    raw = _spans_raw([_one(tmp_path, recs(4, 8), name="a")])[(NP, NI)]["local"][1]
    assert raw == [(0, 240), (240, 480), (540, 1140)]
    assert _bw(tmp_path, recs(1, 3.5), "b")[1] == [(270, 870)]


@pytest.mark.parametrize("message", [_notify, _peer])
def test_wait_gap_ending_in_automated_message(tmp_path, message):
    recs = [_at(_end("e1"), 0), _at(message(), 10), _at(_end("e2"), 11), _at(_human("ok"), 16)]
    assert _bw(tmp_path, recs)[1] == [(660, 960)]
    # The operator types after the message, before the session answered it: no ended turn to wait on.
    recs = [_at(_end("e1"), 0), _at(message(), 10), _at(_human("ok"), 20), _at(_end("e2"), 21), _at(_human("go"), 31)]
    assert _bw(tmp_path, recs, "b")[1] == [(1260, 1860)]


def test_wait_unanswered_last_turn(tmp_path):
    recs = [_at(_end("e1"), 0), _at(_human("ok"), 10), _at(_end("e2"), 11)]
    assert _bw(tmp_path, recs) == ([(600, 660)], [(0, 600)])
    recs = [_at(_end("e1"), 0), _at(_human("ok"), 10), _at(_ask("c1", "q1"), 11)]
    assert _bw(tmp_path, recs, "b") == ([(600, 660)], [(0, 600)])


def test_wait_overnight(tmp_path):
    recs = [_at(_end("e1"), 0), _at(_human("morning"), 14 * 60)]
    assert _bw(tmp_path, recs)[1] == [(0, 50400)]
    acc = _timed(tmp_path, recs, name="b")
    assert (acc.operator, acc.returns) == (0, 1)


def test_wait_belongs_to_the_issue_in_force_at_its_start(tmp_path):
    got = _spans([_one(tmp_path, [*_alpha_head(), _at(_end("e1"), 2), _at(PULL_BETA, 12), _at(_end("e2"), 13),
                                  _at(_human("ok"), 33)])])
    assert got[ALPHA] == {"local": ([(60, 120)], [(120, 720)])}
    assert got[BETA] == {"local": ([(720, 780)], [(780, 1980)])}
    # A client-written command moves the pair while the operator is away: the wait began under alpha.
    got = _spans([_one(tmp_path, [*_alpha_head(), _at(_end("e1"), 2), _at({**PULL_BETA, "isMeta": True}, 3),
                                  _at(_human("ok"), 12), _at(_end("e2"), 13)], name="b")])
    assert got[ALPHA]["local"][1] == [(120, 720)]
    assert got[BETA]["local"] == ([(720, 780)], [])


def test_wait_after_a_dispatch_result_is_the_new_issues(tmp_path):
    """A prompt whose previous record moved the pair starts after the move."""
    call = _call("d1", None, _tool("b1", "Bash", command="bash x/next.sh alpha"), _tool("t2", "Bash", command="y"))
    _, result = _dispatch("b1", "alpha", "Issue-4", 9, "implement", "d1")
    got = _spans([_one(tmp_path, [_at(call, 0), _at(result, 1), _at(_perm("t2", "user_temporary"), 11)])])
    assert got[ALPHA] == {"local": ([], [(60, 660)])}
    assert got[(NP, NI)] == {"local": ([(0, 60)], [])}


def _two_sessions():
    one = [*_alpha_head(), _at(_call("m1", _usage(inp=1)), 4), _at(_end("e1"), 5), _at(_human("ok"), 15)]
    two = [*_alpha_head(), _at(_call("m2", _usage(inp=1)), 5), _at(_end("e2"), 8), _at(_human("ok"), 20)]
    return one, two


def test_spans_two_sessions_at_once(tmp_path):
    one, two = _two_sessions()
    d = tmp_path / "live"
    _write(d / "S1.jsonl", one)
    _write(d / "S2.jsonl", two)
    assert _spans([d])[ALPHA] == {"local": ([(60, 480)], [(300, 1200)])}
    a, b = tmp_path / "h1" / "x", tmp_path / "h2" / "x"
    _write(a / "S1.jsonl", one)
    _write(b / "S2.jsonl", two)
    assert _spans([a, b], hosts={a: "h1", b: "h2"})[ALPHA] == {
        "h1": ([(60, 300)], [(300, 900)]), "h2": ([(60, 480)], [(480, 1200)])}


@pytest.mark.parametrize("archive_first", [True, False])
def test_spans_session_copy_counts_once(tmp_path, archive_first):
    one, _ = _two_sessions()
    live, arch = tmp_path / "live", tmp_path / "h1" / "x"
    _write(live / "S1.jsonl", one, mtime=2_000_000)
    _gz(arch / "S1.jsonl.gz", one, mtime=1_000_000 if archive_first else 3_000_000)
    got = _spans([live, arch], hosts={arch: "h1"}, own_host="me")[ALPHA]
    assert got == {"h1" if archive_first else "me": ([(60, 300)], [(300, 900)])}


def test_spans_own_host_names_live_dirs_only(tmp_path):
    one, two = _two_sessions()
    live, arch = tmp_path / "live", tmp_path / "local" / "x"
    _write(live / "S1.jsonl", one)
    _write(arch / "S2.jsonl", two)
    sources = {}
    got = _spans([live, arch], hosts={arch: "local"}, own_host="me", sources=sources)[ALPHA]
    assert got == {"me": ([(60, 300)], [(300, 900)]), "local": ([(60, 480)], [(480, 1200)])}
    assert {h for h, _, _ in sources[ALPHA]} == {"local"}   # sessions[].host does not change


SPAN_FIXTURES = {
    "time": _time_fixture, "two-steps": _sf_two_steps, "handback": _sf_bg_handback, "unread-agent": _kf_agent_unread,
    "workflow": lambda d: _workflow_session(d, gz=False, stamp=True) or d,
    "nested": lambda d: _nested_chain(d, third=True),
}


@pytest.mark.parametrize("name", SPAN_FIXTURES)
def test_spans_sum_to_wall(tmp_path, name):
    d = SPAN_FIXTURES[name](tmp_path / "f")
    times, spans = _times([d]), _spans([d])
    walls = {p: a.wall() for p, a in times.items() if a.wall()}
    assert walls
    got = {p: sum(e - s for busy, _ in by_host.values() for s, e in busy) for p, by_host in spans.items()}
    assert {p: v for p, v in got.items() if v} == pytest.approx(walls, abs=1e-6)


def test_spans_follow_the_pair_filter(tmp_path):
    d = _time_fixture(tmp_path / "f")
    assert set(_spans([d])) >= {ALPHA, BETA}
    assert set(_spans([d], issue="Issue-5")) == {BETA}
