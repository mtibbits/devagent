#!/usr/bin/env python3
"""Efficiency reviews of recently closed issues (#1168): the library behind scripts/efficiency.sh.

A review is <devdoc>/EfficiencyReviews/<host>/<YYYY-MM-DD>[-N].md. Its first seven lines are a
header naming the host, the UTC time it was written, the issues it covers, the previous review
and its status (open | closed). Coverage is the union of the issues of every CLOSED review in
every host's folder, so hosts that share devDoc share it.

    efficiency.py check  --devdoc <dir> --project <p>
    efficiency.py write  --devdoc <dir> --project <p> --last <N> --figures <file> [--no-calls]
    efficiency.py close  --devdoc <dir> --file <path>
    efficiency.py reopen --devdoc <dir> --file <path>
    efficiency.py due    --config <file> --state-dir <dir> --project <p> --issue <Issue-N> --scope own|all

Exits: 0 done (or nothing to do), 1 refused or failed, 2 usage.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import re
import socket
import sys
import time
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent


def _load(name: str, file: str):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


AT = _load("_efficiency_archive", "archive-transcripts.py")         # the host rule and the [archive] table
DETECT = AT._lib("_efficiency_detect", "statusreport-detect.py")    # the closed-issue rule (completing_cleanup)
TOML = AT._lib("_archive_toml", "_toml.py")                         # the state-file loader and its transact verb (AT's cached copy)

WINDOW_DAYS = 30
REPLACE_TRIES = 5
REPLACE_PAUSE_S = 0.2
ISSUE_DIR_RE = re.compile(r"Issue(-Fork)?-\d+")
REVIEW_NAME_RE = re.compile(r"(\d{4}-\d{2}-\d{2})(?:-([2-9]|[1-9]\d+))?\.md")
HEADER_RES = (
    re.compile(r"host: (.+)"),
    re.compile(r"written: (\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2})"),
    re.compile(r"issues: (Issue(?:-Fork)?-\d+(?: Issue(?:-Fork)?-\d+)*)"),
    re.compile(r"previous: (\(none\)|EfficiencyReviews/[^/]+/\d{4}-\d{2}-\d{2}(?:-\d+)?\.md)"),
    re.compile(r"status: (open|closed)"),
)


class Refusal(Exception):
    """A refusal: exit 1 with the message, nothing changed."""


def warn(msg: str):
    print(msg, file=sys.stderr)


# ---- host and archive --------------------------------------------------------

def resolve_host(environ, table) -> str:
    """DEVAGENT_HOST_ID when set (even empty), else [archive].host_id, else archive-transcripts' default."""
    if "DEVAGENT_HOST_ID" in environ:
        host = environ["DEVAGENT_HOST_ID"]
    elif table and "host_id" in table:
        host = table["host_id"]
    else:
        host = AT.default_host_id(socket.gethostname(), AT.OSRELEASE)
    if not isinstance(host, str) or not AT.HOST_ID.fullmatch(host):
        raise Refusal(f'efficiency: host id must match [A-Za-z0-9._-]+, without ".." and not ".": {host}')
    return host


def archive_table():
    try:
        return AT.load_table(AT.config_path())
    except AT.Refusal as e:
        raise Refusal(f"efficiency: {e}") from None


def archive_dir(table) -> str:
    """The configured transcript archive, or "" when none is configured, it does not resolve, or its
    directory is missing (as actuals.py does: a missing archive is skipped, never fatal)."""
    if not AT.configured(table):
        return ""
    try:
        tdir, _host, _ = AT.resolve(table)
    except AT.Refusal as e:
        warn(f"efficiency: transcript archive skipped: {e}")
        return ""
    if not Path(tdir).is_dir():
        warn(f"efficiency: transcript archive skipped: no archive dir {tdir}")
        return ""
    return tdir


# ---- closed issues -----------------------------------------------------------

def _closed_at(d: Path, now: datetime) -> datetime | None:
    """d's close stamp (the imported completing_cleanup rule) when within WINDOW_DAYS of now, else None."""
    ts = DETECT.completion_timestamp(d)
    return ts if ts and now - ts <= timedelta(days=WINDOW_DAYS) else None


def closed_issues(devdoc: Path, now: datetime) -> dict[str, datetime]:
    """Issue dirs closed by cleanup within WINDOW_DAYS of now."""
    out = {}
    for d in sorted(Path(devdoc).iterdir()):
        if d.is_dir() and ISSUE_DIR_RE.fullmatch(d.name) and (ts := _closed_at(d, now)):
            out[d.name] = ts
    return out


# ---- headers -----------------------------------------------------------------

@dataclass(frozen=True)
class Header:
    host: str
    written: datetime
    issues: tuple
    previous: str
    status: str


def render_header(h: Header) -> str:
    lines = ["---", f"host: {h.host}", f"written: {h.written.isoformat()}", f"issues: {' '.join(h.issues)}",
             f"previous: {h.previous}", f"status: {h.status}", "---"]
    return "\n".join(lines) + "\n"


def _text_lines(text: str, maxsplit: int = -1) -> list[str]:
    """text split on \\n (at most maxsplit times), one trailing \\r stripped from each part."""
    return [ln[:-1] if ln.endswith("\r") else ln for ln in text.split("\n", maxsplit)]


def _lines(text: str, n: int) -> list[str] | None:
    """The first n lines with their line ending stripped, or None if fewer."""
    parts = _text_lines(text, n)
    return parts[:n] if len(parts) > n else None


def parse_header(text: str, folder: str | None = None) -> Header | None:
    lines = _lines(text, 7)
    if lines is None or lines[0] != "---" or lines[6] != "---":
        return None
    vals = []
    for rx, line in zip(HEADER_RES, lines[1:6]):
        m = rx.fullmatch(line)
        if not m:
            return None
        vals.append(m.group(1))
    host, written, issues, previous, status = vals
    if not AT.HOST_ID.fullmatch(host) or (folder is not None and host != folder):
        return None
    try:
        when = datetime.fromisoformat(written)
    except ValueError:
        return None
    return Header(host, when, tuple(issues.split(" ")), previous, status)


def _replace(tmp: Path, path: Path):
    """os.replace, retried a bounded number of times on a refusal (Windows and WSL /mnt/c hold files open)."""
    for attempt in range(REPLACE_TRIES):
        try:
            os.replace(tmp, path)
            return
        except PermissionError:
            if attempt == REPLACE_TRIES - 1:
                raise
            time.sleep(REPLACE_PAUSE_S)


def set_status(path: Path, status: str):
    """Rewrite only line 6 (status), keeping its line ending and the file's mode."""
    path = Path(path)
    data = path.read_bytes()
    lines = data.split(b"\n", 6)
    if len(lines) < 7 or not re.fullmatch(rb"status: (open|closed)\r?", lines[5]):
        raise Refusal(f"efficiency: cannot read the header of {path}")
    cr = b"\r" if lines[5].endswith(b"\r") else b""
    lines[5] = b"status: " + status.encode() + cr
    tmp = path.with_name(path.name + ".tmp")
    mode = os.stat(path).st_mode & 0o7777
    try:
        with open(tmp, "wb") as f:
            f.write(b"\n".join(lines))
        os.chmod(tmp, mode)
        _replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


# ---- reviews -----------------------------------------------------------------

@dataclass(frozen=True)
class Review:
    path: Path
    rel: str
    key: tuple
    header: Header


def review_key(name: str) -> tuple | None:
    m = REVIEW_NAME_RE.fullmatch(name)
    if not m:
        return None
    return (m.group(1), int(m.group(2) or 1))


def reviews(devdoc: Path, host: str) -> list[Review]:
    """Every review-named file under <devdoc>/EfficiencyReviews/<host-id>/. This host's unparseable
    review refuses (fail closed); another host's is skipped with a warning: it covers nothing and is
    never a previous review."""
    root = Path(devdoc) / "EfficiencyReviews"
    out = []
    if not root.is_dir():
        return out
    for folder in sorted(root.iterdir()):
        if not folder.is_dir() or not AT.HOST_ID.fullmatch(folder.name):
            continue
        for f in sorted(folder.iterdir()):
            key = review_key(f.name)
            if key is None or not f.is_file():
                continue
            rel = f"EfficiencyReviews/{folder.name}/{f.name}"
            with open(f, encoding="utf-8", errors="replace") as fh:
                head = "".join(fh.readline() for _ in range(7))   # the header only, not the body
            h = parse_header(head, folder.name)
            if h is None:
                if folder.name == host:
                    raise Refusal(f"efficiency: cannot read the header of {rel}; fix or delete it")
                warn(f"efficiency: skipped {rel}: its header does not parse (it covers nothing)")
                continue
            out.append(Review(f, rel, key, h))
    return out


def covered(rs: list[Review]) -> set[str]:
    return {i for r in rs if r.header.status == "closed" for i in r.header.issues}


def open_of_host(rs: list[Review], host: str) -> list[Review]:
    return sorted((r for r in rs if r.header.host == host and r.header.status == "open"), key=lambda r: r.key)


def previous_review(rs: list[Review]) -> Review | None:
    closed = [r for r in rs if r.header.status == "closed"]
    return max(closed, key=lambda r: (r.header.written, r.rel)) if closed else None


# ---- figures (cost-report --project <p> --time --json, #1167's keys) ----------

KINDS = ("model", "tests", "ci", "devagent", "git", "agents", "other")
KIND_FIELDS = ("model_main", "model_sub") + KINDS[1:]
KIND_LABELS = ("model (main)", "model (subagents)", "tests", "ci", "devagent", "git", "agents", "other")
MIN_BUSY_S = 180   # #1167's floor: below it a rate is noise
STEP_COLUMNS = ("step", "busy h", "main model h", "sub model h", "tests h", "ci h", "devagent h", "git h",
                "agents h", "other h", "M tokens", "M/busy h", "busy share", "token share")
NEEDS_1167 = 'this needs #1167 ("Report per-step time and labelled waits in cost-report")'


def read_figures(path: Path, project: str):
    """({issue: object}, time_rule) of cost-report's JSON Lines, keeping only <project>/<Issue-N> objects."""
    objs, rule = {}, None
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            if not line.strip():
                continue
            try:
                o = json.loads(line)
            except ValueError:
                o = None
            if not isinstance(o, dict):
                raise Refusal(f"efficiency: cost-report output line {n} is not a JSON object")
            issue = o.get("issue")
            if o.get("project") != project or not isinstance(issue, str) or not ISSUE_DIR_RE.fullmatch(issue):
                continue
            if not isinstance(o.get("steps"), dict) or not isinstance(o.get("time_rule"), dict):
                raise Refusal(f"efficiency: cost-report gave {project}/{issue} no per-step figures (steps) - "
                              f"{NEEDS_1167}")
            if rule is not None and o["time_rule"] != rule:
                raise Refusal(f"efficiency: cost-report gave {project} pairs with different time_rule values")
            missing = _missing_keys(o)
            if missing:
                raise Refusal(f"efficiency: cost-report gave {project}/{issue} figures without {missing}, "
                              f"a key of #1167's per-step shape")
            rule = o["time_rule"]
            objs[issue] = o
    return objs, rule


TIME_RULE_KEYS = ("idle_gap_s", "tool_gap_s", "attention_cap_s")


def _missing_keys(o: dict) -> str | None:
    """The first key of #1167's shape that o lacks (time_rule, then each step's), named; None if whole."""
    for k in TIME_RULE_KEYS:
        if not isinstance(o["time_rule"].get(k), (int, float)):
            return f"time_rule.{k}"
    for step, s in o["steps"].items():
        if not isinstance(s, dict):
            return f"steps.{step}"
        for k in ("agent_busy_s", "total"):
            if not isinstance(s.get(k), (int, float)):
                return f"steps.{step}.{k}"
        kinds = s.get("busy_by_kind_s")
        for side in ("main", "subagents"):
            if not isinstance(kinds, dict) or not isinstance(kinds.get(side), dict):
                return f"steps.{step}.busy_by_kind_s.{side}"
            for k in KINDS:
                if not isinstance(kinds[side].get(k), (int, float)):
                    return f"steps.{step}.busy_by_kind_s.{side}.{k}"
    return None


def window(closed: dict, covered_ids: set, measured: set, last: int):
    """(win, not_measured, waiting): the uncovered closed issues with figures, newest first, cut at last."""
    def newest_first(ids):
        return sorted(ids, key=lambda i: (-closed[i].timestamp(), i))
    uncovered = set(closed) - covered_ids
    ready = newest_first(uncovered & measured)
    return ready[:last], newest_first(uncovered - measured), ready[last:]


def step_rows(objs: list):
    """(rows, totals): per step, seconds and tokens summed over objs; rows by busy descending, then name."""
    def zero(step):
        return {"step": step, "busy": 0.0, "tokens": 0.0, **{k: 0.0 for k in KIND_FIELDS}}
    acc, totals = {}, zero("**total**")
    for o in objs:
        for step, s in o["steps"].items():
            r = acc.setdefault(step, zero(step))
            kinds = s["busy_by_kind_s"]
            add = {"busy": s["agent_busy_s"], "tokens": s["total"],
                   "model_main": kinds["main"]["model"], "model_sub": kinds["subagents"]["model"]}
            for k in KINDS[1:]:
                add[k] = kinds["main"][k] + kinds["subagents"][k]
            for k, v in add.items():
                r[k] += v
                totals[k] += v
    rows = sorted(acc.values(), key=lambda r: (-r["busy"], r["step"]))
    return rows, totals


def _h(s: float) -> str:
    return f"{s / 3600:.2f}"


def _share(x: float, total: float) -> str:
    return f"{100 * x / total:.1f}%" if total else "-"


def row_cells(r: dict, totals: dict) -> list[str]:
    rate = f"{r['tokens'] / 1e6 / (r['busy'] / 3600):.2f}" if r["busy"] >= MIN_BUSY_S else "-"
    return ([r["step"], _h(r["busy"])] + [_h(r[k]) for k in KIND_FIELDS]
            + [f"{r['tokens'] / 1e6:.2f}", rate, _share(r["busy"], totals["busy"]),
               _share(r["tokens"], totals["tokens"])])


FINDINGS_HEADINGS = (
    "### 1. Which kind of waiting (not `model`) took the most busy time, in which steps, and what would cut it?",
    "### 2. Which step spent the most tokens per busy hour, and is that warranted?",
    "### 3. What moved since the previous review, and did its proposals help?",
    "### 4. Proposals",
)
PLACEHOLDER = "(answer here)"


def render(project, host, now, win, not_measured, time_rule, rows, totals, previous) -> str:
    """The review file: header, figures and the four Findings questions with placeholders."""
    written = now.astimezone(timezone.utc).replace(microsecond=0)
    prev_rel = previous.rel if previous else "(none)"
    head = render_header(Header(host, written, tuple(win), prev_rel, "open"))
    mins = ", ".join(f"{k} {time_rule[k + '_s'] / 60:g} min" for k in ("idle_gap", "tool_gap", "attention_cap"))
    def table_row(cells):
        return "| " + " | ".join(cells) + " |"
    out = [f"# Efficiency review: {project}, {written.date().isoformat()} ({host})", "",
           f"Covered (newest first): {', '.join(win)}",
           f"Not measured on this host: {', '.join(not_measured) if not_measured else '(none)'}",
           f"Time rule: {mins}", "", "## Per step", "",
           table_row(STEP_COLUMNS), "|---|" + "---:|" * (len(STEP_COLUMNS) - 1)]
    out += [table_row(row_cells(r, totals)) for r in rows]
    out += [table_row(row_cells(totals, totals)), "", "## Totals by kind", "",
            "| kind | hours | share of busy |", "|---|---:|---:|"]
    out += [table_row([label, _h(totals[k]), _share(totals[k], totals["busy"])])
            for label, k in zip(KIND_LABELS, KIND_FIELDS)]
    out += [table_row(["busy", _h(totals["busy"]), "100.0%" if totals["busy"] else "-"]), "",
            f"Tokens: {totals['tokens'] / 1e6:.2f} M input-token equivalents", "", "## Previous review", "",
            f"Previous review: {previous.rel}" if previous else "This is the first review.", "", "## Findings"]
    for q in FINDINGS_HEADINGS:
        out += ["", q, PLACEHOLDER]
    return head + "\n" + "\n".join(out) + "\n"


def create_exclusive(folder: Path, date: str, text: str, before=None) -> Path:
    """Publish text at <folder>/<date>.md, else <date>-2.md, -3, ...: written to a temp name outside the
    review pattern, then given its name by archive-transcripts' _publish (never over an existing file),
    mode 0666 & ~umask."""
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    tmp = folder / f".efficiency-{os.getpid()}-{time.time_ns()}.tmp"
    fd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY | getattr(os, "O_BINARY", 0), 0o666)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(text.encode("utf-8"))
        n = 1
        while True:
            path = folder / (f"{date}.md" if n == 1 else f"{date}-{n}.md")
            if before is not None:
                before(path)
            try:
                AT._publish(tmp, path)   # never over an existing file; covers mounts without hard links
                return path
            except FileExistsError:
                n += 1
    finally:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass


# ---- Findings ----------------------------------------------------------------

PROPOSAL_RE = re.compile(r"- Proposal:(?P<title>.*) \(row: (?P<step>[^,]*), (?P<col>[^)]*)\)")
NO_PROPOSAL_RE = re.compile(r"- No proposal: (?P<reason>.*\S.*)")
PROPOSAL_COLUMNS = KINDS + ("tokens",)
MAX_PROPOSALS = 3


def table_steps(text: str) -> set[str]:
    """The step cells of the ## Per step table: not its header row, its separator or **total**."""
    lines = _text_lines(text)
    try:
        i = lines.index("## Per step") + 1
    except ValueError:
        return set()
    while i < len(lines) and not lines[i].startswith("|"):
        i += 1
    table = []
    while i < len(lines) and lines[i].startswith("|"):
        table.append(lines[i])
        i += 1
    steps = {ln.split("|")[1].strip() for ln in table[2:]}
    return steps - {"**total**"}


def findings_problem(text: str, steps: set) -> str | None:
    """The first problem in the ## Findings section, or None."""
    lines = _text_lines(text)
    if lines.count("## Findings") != 1:
        return "the review needs exactly one '## Findings' line"
    body = lines[lines.index("## Findings") + 1:]
    for n, h in enumerate(FINDINGS_HEADINGS, 1):
        if body.count(h) != 1:
            return f"missing heading {n}" if h not in body else f"heading {n} appears more than once"
    sections, cur = {}, None
    for ln in body:
        if ln.startswith("## ") or ln.startswith("### "):
            nxt = 0 if cur is None else cur + 1
            if nxt >= len(FINDINGS_HEADINGS) or ln != FINDINGS_HEADINGS[nxt]:
                return f"unexpected heading: {ln}"
            cur = nxt
            sections[cur] = []
        elif cur is not None:
            sections[cur].append(ln)
        elif ln.strip():
            return f"text before heading 1: {ln}"
    for n in range(len(FINDINGS_HEADINGS)):
        if any(ln.strip() == PLACEHOLDER for ln in sections[n]):
            return f"placeholder left under heading {n + 1}"
    for n in range(len(FINDINGS_HEADINGS)):
        if not any(ln.strip() for ln in sections[n]):
            return f"empty answer under heading {n + 1}"
    props, none = 0, 0
    four = [ln for ln in sections[3] if ln.strip()]
    for ln in four:
        if NO_PROPOSAL_RE.fullmatch(ln):
            none += 1
            continue
        m = PROPOSAL_RE.fullmatch(ln)
        if not m:
            return f"line under heading 4 is in neither form: {ln}"
        if not m["title"].strip():
            return f"empty capture title: {ln}"
        if m["col"] not in PROPOSAL_COLUMNS:
            return f"column '{m['col']}' is not one of {', '.join(PROPOSAL_COLUMNS)}: {ln}"
        if m["step"] not in steps:
            return f"step '{m['step']}' is not in the per-step table: {ln}"
        props += 1
    if none and len(four) > 1:
        return "No proposal beside a proposal (a '- No proposal:' line must be the only line under heading 4)"
    if props > MAX_PROPOSALS:
        return f"more than three proposals ({props})"
    return None


# ---- close / reopen ------------------------------------------------------------

def _own_review(devdoc: Path, file: Path, host: str):
    """(path, rel) of a review file of this host under devdoc, both sides canonicalised, or Refusal."""
    real = Path(os.path.realpath(file))
    want = Path(os.path.realpath(Path(devdoc) / "EfficiencyReviews" / host))
    if real.parent != want or review_key(real.name) is None or not real.is_file():
        raise Refusal(f"efficiency: {file} is not a review of this host "
                      f"(EfficiencyReviews/{host}/<YYYY-MM-DD>[-N].md under {devdoc})")
    return real, f"EfficiencyReviews/{host}/{real.name}"


def _read_review(path: Path, rel: str, host: str):
    text = path.read_text(encoding="utf-8", errors="replace")
    h = parse_header(text, host)
    if h is None:
        raise Refusal(f"efficiency: cannot read the header of {rel}; fix or delete it")
    return text, h


def close(devdoc: Path, file: Path, host: str, check_only: bool = False) -> str:
    """rel of the review once its status is closed; with check_only, the checks alone, nothing written."""
    path, rel = _own_review(devdoc, file, host)
    text, h = _read_review(path, rel, host)
    if h.status != "open":
        raise Refusal(f"efficiency: {rel} is already closed")
    problem = findings_problem(text, table_steps(text))
    if problem:
        raise Refusal(f"efficiency: {rel} cannot close: {problem}")
    if not check_only:
        set_status(path, "closed")
    return rel


def reopen(devdoc: Path, file: Path, host: str):
    path, rel = _own_review(devdoc, file, host)
    _text, h = _read_review(path, rel, host)
    if h.status != "open":
        set_status(path, "open")


# ---- due (#1169): the review nudge cleanup prints ----------------------------

DUE_TABLE = "efficiency_closed_here"   # [efficiency_closed_here] in <state-dir>/<p>.toml: Issue-N = true
DUE_AGE_DAYS = 21
DUE_EVERY_DEFAULT = 10
DUE_EVERY_MAX = 999_999_999            # 9 digits, the bound --last uses
DUE_EVERY_RE = re.compile(r"0|[1-9][0-9]{0,8}")
REVIEW_LAST_DEFAULT = 10               # must equal efficiency.sh's last=10
ISSUE_ID_RE = re.compile(r"[A-Za-z0-9_-]+")   # the shape state.sh's _state_issue_id_ok checks
TRANSACT_GROUPS = ("--print-old", "--snapshot", "--restore", "--set", "--unset")


def _bare(e: Exception) -> str:
    """An exception's text without a leading "efficiency: " (the due warnings carry their own prefix)."""
    text = str(e)
    return text[len("efficiency: "):] if text.startswith("efficiency: ") else text


def due_every(table: dict | None) -> int:
    """[project.<q>].efficiency_review_every: absent 10; an int (not a bool) or a quoted one, 0..999999999."""
    if not table or "efficiency_review_every" not in table:
        return DUE_EVERY_DEFAULT
    v = table["efficiency_review_every"]
    if isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= DUE_EVERY_MAX:
        return v
    if isinstance(v, str) and DUE_EVERY_RE.fullmatch(v):
        return int(v)
    try:
        shown = TOML._emit_value(v)
    except TypeError:
        shown = f"a {type(v).__name__}"
    raise Refusal(f"efficiency_review_every must be a whole number from 0 to 999999999 (a quoted one too), "
                  f"not {shown}")


def _due_table(data: dict) -> dict:
    t = data.get(DUE_TABLE, {})
    if not isinstance(t, dict):
        raise Refusal(f"[{DUE_TABLE}] is not a table")
    return t


def due_entries(data: dict) -> list[str]:
    """The listed ids: keys of [efficiency_closed_here] valued true that a review can cover (Issue-N), sorted."""
    return sorted(k for k, v in _due_table(data).items() if v is True and ISSUE_DIR_RE.fullmatch(k))


def due_junk(data: dict) -> list[str]:
    """Keys --due never writes (a value other than true, or not an Issue-N id), to prune. A dotted key
    cannot be addressed through _toml's dotted paths, and a transact group token would switch its
    argument bucket: both are left alone, ignored and never counted."""
    return sorted(k for k, v in _due_table(data).items()
                  if (v is not True or not ISSUE_DIR_RE.fullmatch(k))
                  and "." not in k and k not in TRANSACT_GROUPS)


def due_classify(devdoc: Path, ids, now: datetime) -> tuple[dict[str, datetime], list[str]]:
    """(live, stale) over due_entries ids: live holds those _closed_at dates (so a later cleanup_open
    undoes a close and the newest cleanup wins); stale holds every other id (no dir, no stamp, or older)."""
    live, stale = {}, []
    for i in ids:
        d = Path(devdoc) / i
        ts = _closed_at(d, now) if d.is_dir() else None
        if ts:
            live[i] = ts
        else:
            stale.append(i)
    return live, stale


def due_line(q: str, n: int, oldest_days: int) -> str:
    line = (f"efficiency review due for {q}: {n} issue(s) closed on this host are not yet reviewed, "
            f"the oldest {max(0, oldest_days)} day(s) ago; run /devagent:efficiency {q}")
    return line + (f" --last {n}" if n > REVIEW_LAST_DEFAULT else "")


def due_record(state: Path, issue: str, stale: list[str]) -> str | None:
    """Set [efficiency_closed_here].<issue> = true and unset the stale ids, in one locked _toml transact
    (which keeps its refusal to rewrite a commented file). None on success, else the reason."""
    if not Path(state).is_file():
        return f"no state file {state}"    # transact would raise and leave a stray .lock
    argv = ["transact", str(state), "--set", "bool", f"{DUE_TABLE}.{issue}", "true"]
    if stale:
        argv += ["--unset", *[f"{DUE_TABLE}.{s}" for s in stale]]
    try:
        rc = TOML.main(argv)
    except (OSError, ValueError) as e:
        return f"_toml transact failed: {e}"
    if rc == 1:
        return f"{state} holds a comment (see above)"
    return None if rc == 0 else f"_toml transact exit {rc}"


def _devdoc_of(table: dict | None) -> Path:
    d = (table or {}).get("devdoc_dir")
    if not isinstance(d, str) or not d:
        raise Refusal("no devdoc_dir")
    return Path(os.path.expanduser(d))


def _due_record_close(a, projects: dict, now: datetime) -> int:
    """Record a.issue in a.project's list, pruning stale and junk entries. 0 recorded, 1 not."""
    p, issue = a.project, a.issue
    if not ISSUE_DIR_RE.fullmatch(issue):
        warn(f"efficiency: --due: {issue} not recorded for {p}: no review can cover an id that is not "
             f"Issue-N or Issue-Fork-N")
        return 0
    state = Path(a.state_dir) / f"{p}.toml"
    stale = []
    if state.is_file():
        # Accepted race (register L337): stale is decided here, outside the lock, because transact cannot
        # decide inside it. The only possible loss is an entry another session re-adds, for an id this run
        # judged stale, between this read and the lock. The closing issue itself is never unset.
        try:
            data = TOML._load(state, retry=True)
            ids = [i for i in due_entries(data) if i != issue]
            devdoc = _devdoc_of(projects.get(p))
            if devdoc.is_dir():
                stale = due_classify(devdoc, ids, now)[1]
            stale += [k for k in due_junk(data) if k != issue]
        except (Refusal, OSError, ValueError) as e:
            warn(f"efficiency: --due: {p}: stale entries not pruned: {_bare(e)}")
            stale = []
    reason = due_record(state, issue, stale)
    if reason is None:
        return 0
    warn(f"efficiency: --due: {issue} not recorded for {p}: {reason}")
    return 1


def _due_count(q: str, table: dict | None, state_dir: Path, host: str, now: datetime) -> str | None:
    """q's due line, or None. Reads q's list first: a project with no entries is skipped unread."""
    state = Path(state_dir) / f"{q}.toml"
    if not state.is_file():
        return None
    ids = due_entries(TOML._load(state, retry=True))
    if not ids:
        return None
    every = due_every(table)
    if every == 0:
        return None
    devdoc = _devdoc_of(table)
    if not devdoc.is_dir():
        raise Refusal(f"devdoc_dir {devdoc} is not a directory")
    live, _stale = due_classify(devdoc, ids, now)
    # coverage only removes entries, so a project not due before it is not due after: skip the scan
    if len(live) < every and (not live or (now - min(live.values())).days < DUE_AGE_DAYS):
        return None
    done = covered(reviews(devdoc, host))
    counted = [ts for i, ts in live.items() if i not in done]
    if not counted:
        return None
    n, oldest = len(counted), (now - min(counted)).days
    return due_line(q, n, oldest) if n >= every or oldest >= DUE_AGE_DAYS else None


def cmd_due(a, now) -> int:
    if not ISSUE_ID_RE.fullmatch(a.issue):   # belt and braces: efficiency.sh checks first
        warn(f"efficiency.sh: --due needs an issue id of letters, digits, _ and -: '{a.issue}'")
        return 2
    try:
        config = TOML._load(Path(a.config), retry=True)
    except (OSError, ValueError) as e:
        raise Refusal(f"efficiency: --due: cannot read {a.config}: {e}") from None
    table = config.get("project")
    projects = {k: v for k, v in table.items() if isinstance(v, dict)} if isinstance(table, dict) else {}
    # The close is recorded before any efficiency_review_every read: a bad or 0 value never blocks it.
    rc = _due_record_close(a, projects, now)
    try:
        _table, host = _host()
    except Refusal as e:
        warn(f"efficiency: --due: nothing counted: {_bare(e)}")
        return 1
    for q in ([a.project] if a.scope == "own" else sorted(projects)):
        try:
            line = _due_count(q, projects.get(q), Path(a.state_dir), host, now)
        except (Refusal, OSError, ValueError, KeyError) as e:
            warn(f"efficiency: --due: {q} not counted: {_bare(e)}")
            continue
        if line:   # printed only once the project has been read whole (register L343)
            print(line)
    return rc


# ---- CLI -----------------------------------------------------------------------

def _open_refusal(r: Review, project: str) -> Refusal:
    return Refusal(f"efficiency: an open review of this host exists: {r.path} - close it with "
                   f"/devagent:efficiency {project} --close {r.path}, or delete it")


def _host():
    """(the [archive] table, this host's id)."""
    table = archive_table()
    return table, resolve_host(os.environ, table)


def _context(devdoc: Path, project: str):
    if not Path(devdoc).is_dir():
        raise Refusal(f"efficiency: devdoc_dir {devdoc} is not a directory")
    table, host = _host()
    rs = reviews(devdoc, host)
    mine = open_of_host(rs, host)
    if mine:
        raise _open_refusal(mine[0], project)
    return table, host, rs


def cmd_check(a, now) -> int:
    table, host, rs = _context(a.devdoc, a.project)
    uncovered = set(closed_issues(a.devdoc, now)) - covered(rs)
    print(f"host={host}")
    print(f"archive={archive_dir(table)}")
    if uncovered:
        print("scan=yes")
    else:
        print("scan=no")
        print("reason=no issue closed in the last 30 days is uncovered")
    return 0


def cmd_write(a, now) -> int:
    _table, host, rs = _context(a.devdoc, a.project)
    closed = closed_issues(a.devdoc, now)
    objs, rule = ({}, None) if a.no_calls else read_figures(a.figures, a.project)
    win, not_measured, waiting = window(closed, covered(rs), set(objs), a.last)
    p = a.project
    if not win:
        if not not_measured:
            print(f"efficiency: {p}: no review written - no issue closed in the last 30 days is uncovered")
        else:
            print(f"efficiency: {p}: no review written - none of the {len(not_measured)} uncovered closed "
                  f"issue(s) has figures on this host (not measured: {' '.join(not_measured)})")
        return 0
    rows, totals = step_rows([objs[i] for i in win])
    written = now.astimezone(timezone.utc).replace(microsecond=0)
    text = render(p, host, written, win, not_measured, rule, rows, totals, previous_review(rs))
    path = create_exclusive(Path(a.devdoc) / "EfficiencyReviews" / host, written.date().isoformat(), text)
    try:
        mine = open_of_host(reviews(a.devdoc, host), host)
        if mine and mine[0].path != path:
            raise _open_refusal(mine[0], p)
    except BaseException:
        path.unlink()
        raise
    print(f"efficiency: {p}: {len(win)} issue(s) in the window: {' '.join(win)}; {len(not_measured)} not "
          f"measured on this host; {len(waiting)} waiting past --last")
    print(f"project: {p}")
    print(f"wrote: {path}")
    return 0


def cmd_close(a, now) -> int:
    print(close(a.devdoc, a.file, _host()[1], a.check))
    return 0


def cmd_reopen(a, now) -> int:
    reopen(a.devdoc, a.file, _host()[1])
    return 0


def _parser():
    ap = argparse.ArgumentParser(prog="efficiency.py", description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("check", "write"):
        s = sub.add_parser(name)
        s.add_argument("--devdoc", type=Path, required=True)
        s.add_argument("--project", required=True)
    w = sub.choices["write"]
    w.add_argument("--last", type=int, required=True)
    w.add_argument("--figures", type=Path, required=True)
    w.add_argument("--no-calls", action="store_true",
                   help="cost-report found no calls for the project: every uncovered issue is not measured")
    for name in ("close", "reopen"):
        s = sub.add_parser(name)
        s.add_argument("--devdoc", type=Path, required=True)
        s.add_argument("--file", type=Path, required=True)
    sub.choices["close"].add_argument("--check", action="store_true",
                                      help="run the close checks and print the path; change nothing")
    d = sub.add_parser("due")
    d.add_argument("--config", type=Path, required=True)
    d.add_argument("--state-dir", type=Path, required=True)
    d.add_argument("--project", required=True)
    d.add_argument("--issue", required=True)
    d.add_argument("--scope", choices=("own", "all"), required=True)
    return ap


def main(argv, now: datetime | None = None) -> int:
    try:
        a = _parser().parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    now = now or datetime.now(timezone.utc)
    try:
        return {"check": cmd_check, "write": cmd_write, "close": cmd_close, "reopen": cmd_reopen,
                "due": cmd_due}[a.cmd](a, now)
    except Refusal as e:
        print(str(e), file=sys.stderr)
        return 1


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", newline="\n")
        except (AttributeError, ValueError):
            pass
    sys.exit(main(sys.argv[1:]))
