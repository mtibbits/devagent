#!/usr/bin/env python3
"""Token cost per (project, issue) and per workflow step, from Claude Code transcripts.

Every API call in a session transcript records its token usage. This charges
each call to the session's current (project, issue) pair and to the devAgent
step running when it was made. The pair is set, project and issue together,
by a next.sh `dispatch:` header, a typed `/devagent:pull <project> <N>
[--origin|--fork]` (the older positional source token too), or a typed command
naming a known project and an issue; a typed issue with no project keeps the
pair only for the same issue, else it is `(no project)`. --project=NAME reads
as --project NAME, except in note text after the project or the issue. A bare
issue number N counts only right where the command's
grammar puts the issue (BARE_ISSUE), never in note text. It is Issue-Fork-N
when --fork follows it; else the project's issue in force when that ends in -N,
as Issue-Fork-N does (save after --origin); else Issue-N. A typed pull is
Issue-Fork-N for --fork or the older `fork` token, else Issue-N; a `pulled <id>`
line replaces that from the typed pull on, when it is the only one in the result
of a Bash call running pull.sh with the same project and names the same number
(#891). A pull with no typed command moves nothing. The step is the last
header's, or a step invoked directly (a typed /devagent:<step>, or a Skill
call to devagent:<step>). A subagent is
charged to the pair and step that launched it, through the toolUseId in its
.meta.json; a workflow agent (subagents/workflows/<run>/agent-*.jsonl, whose
meta has none) through the Workflow tool call whose result names its run id.
A subagent's own Agent and Task launches carry its pair and step, to any depth
(#1053). An id no read transcript launched is (no project)/(no issue), and so
are the agents of a Workflow that a subagent launched: run ids are read from
the main transcript only. Under --time, a subagent's
wait on a Workflow it launched stays busy, beside those agents' own time.
Since #1099 a tokenless pull attributes, reversing #730's no-op: a past
transcript's failed tokenless pull now charges to `Issue-N`.

Transcripts are read from the current directory's dir under
<CLAUDE_CONFIG_DIR or ~/.claude>/projects, from every dir there with
--project, --all-dirs or --overhead, or from --transcripts, which overrides
them. --archive <dir> reads a scripts/archive-transcripts.sh archive
(<dir>/<host>/<cwd-slug>/<session>.jsonl.gz) and, alone, nothing live; the
live dirs are added by --all-dirs, --project, --overhead or --transcripts. A transcript is
read as .jsonl or .jsonl.gz. One API call (message id) is counted once across
every file read, so a session archived on two hosts and still live counts
once; a session is its sessionId. Under a pair filter, a subagent transcript
is read only when the report prints the pair it is charged to or a pair a read
session launched it under, or when a copy of it is read for that reason; its
.meta.json is read regardless (--overhead reads every transcript, #1084). A
report that prints (no project)/(no issue) also reads every subagent transcript
of a session holding a launch id its main transcript lacks: only they can tell
a nested agent from an unmatched one. --json
prints one JSON object per (project, issue) with the transcript files it came
from and, under "raw" (#735), its
unweighted token counts per message.model and class, main and subagent calls
together (a call with no model is "(unknown)"; an all-zero model has no entry):
the weighted sum of raw is total, to rounding.

--overhead (#732) reports the (no project)/(no issue) calls as overhead per
project, each placed by the first rule that applies: the session's most
recent earlier hint (a typed /devagent:<cmd> naming a known project and no
issue, or a Bash call assigning DEVAGENT_PROJECT a known project; a hint
never moves the pair), else the project whose source_dir, worktree_root
(default <source_dir>-wt) or devdoc_dir holds the record's cwd (longest
match, spec 8.1 path containment; a tie between projects is unassigned),
else (unassigned) <cwd>. A subagent follows its launch's placement; one launched
by a subagent is placed by its own cwd. Calls
and totals sum to the (no project)/(no issue) pair; session counts can
overlap across lines.

Records stream, so memory does
not grow with transcript size; under --time it grows by one 16-byte uuid key
per user/assistant record (about 150 bytes with set overhead) and one span
per busy run, and, per transcript while it is read, one kind per tool call and
one call id per task id a result names; per pair, one small accumulator per step.
Each agent a subagent launches adds one launch id.

Cost is in input-token equivalents: each token class weighted by its price
relative to the base input price (WEIGHTS). A session re-reads its whole
context on every call, so cache reads dominate a long session; that is what
next.sh's phase breaks cut.

--time adds agent and operator time per pair (#733), from the timestamps of
user and assistant records only: attachments, queue operations and other
record types are invisible, and so are client-injected user records (isMeta,
isCompactSummary, isVisibleInTranscriptOnly, <local-command…> text). Each
interval between consecutive records of one transcript is a wait when the
later record answers a still-pending tool_use (any unanswered one, not only
the previous record's) or is a task-notification hand-back; a wait counts as
agent time when it is at most tool_gap, any other interval when it is at
most idle_gap, all or nothing (a peer message is not a wait). An interval
ending in an operator event is never agent time. A wait on an agent launch
whose subagent transcript was read, or was not read because the report prints no
pair it belongs to, is not busy time of the transcript that launched it, main or
subagent: the launched agent's own records carry the work. Agent busy time sums every transcript's busy
intervals (parallel subagents add); agent wall time, the headline, is the
length of their union. Operator events come from main sessions only: a
message with origin human, a user_temporary permission decision, the answer
to an AskUserQuestion or ExitPlanMode prompt, or, by fallback, a no-origin typed user message (not a notification, an
Another Claude session message or local-command output). An event adds its
latency since the previous record when that is at most attention_cap, else
counts a return after absence and adds 0; a typed message whose previous
record is not an end_turn was queued while the agent worked and adds 0.
Time is charged to the pair in force before the record's own events (a
typed /devagent:pull's latency is the prior pair's), and subagent time to
the pair that launched it, as cost is. A record whose uuid was already read
in any file adds nothing, so a live session and its archived copy count once.
The same pass records when a main session waited for the operator (#1343, Clock);
nothing here prints it, actuals.py asks collect() for it.

Under --time, time is also kept per (pair, step), and each busy interval gets
one kind (#1167). Main-session time takes the step in force before the record's
own events, as the pair does; subagent time takes its launch's step, as its cost
does; a wait on a background command or a Monitor lands on the step in force
when its hand-back arrives. A pair's steps sum to its agent busy time, and a step
with time but no API call still gets a row. The kinds, by how the interval ends:
  model     an assistant record (the model generating, API latency included);
  tests     the result or hand-back of a call that runs or waits on a test suite;
  ci        the result or hand-back of a call that waits on CI;
  devagent  the result or hand-back of a call that runs a devagent script;
  git       the result or hand-back of a git or gh call not classed as ci;
  agents    a wait on an agent counted as busy here: a launch with no subagent
            file, or one whose read was attempted and failed, a Workflow that a
            subagent launched, an id-less agent hand-back, and a SendMessage's
            hand-back;
  other     anything else: other tools, a Bash, PowerShell or Monitor call that
            matches no row, a hand-back matched by no id, and a non-wait gap
            that is busy under idle_gap.
Each kind is tagged main or subagent by the transcript it came from. A wait finds
its call by tool_use_id, a hand-back by <tool-use-id>; one with no known
<tool-use-id> takes the kind of the call whose result named its <task-id> (a
Monitor's `Monitor started (task <id>`, a background Bash or PowerShell call's
`running in background with ID: <id>`, an Agent's `agentId: <id>`; the first
naming wins). A task-id match sets only the kind: it never makes a linked wait,
so an id-less agent hand-back stays main busy even when the agent's file was
read and charged (counted twice, as before #1167), labelled agents. A blocking
TaskOutput takes the kind of the task it names. Bash, PowerShell and Monitor
calls are matched on their command, by these rules in order:
  1. Split, respecting '…', "…" and backslash, on unquoted &&, ||, &, ;, |,
     newlines, ( and ). A here-document body (<<WORD, <<-WORD, <<'WORD' or
     <<"WORD", never <<<) is skipped through its WORD line, one opened inside
     $(…) too; $(…) (nesting counted) and backticks, inside "…" as well, are
     cut out as substitutions; backslash-newline joins lines; an unquoted #
     starting a word comments to end of line. For PowerShell a backslash is
     literal and a backtick escapes the next character.
  2. Skip each segment's leading VAR=value assignments, the keywords do, then,
     else, if, while, until and ! (and elif, fi, done and esac, a gap-fill of
     the issue's list), and the wrappers time, timeout <n>, nohup and env. A
     segment left empty matches no row.
  3. A `bash -c` or `-lc` string, also after `wsl.exe -e` or `wsl.exe -d
     <distro> --`, is split by rule 1 and its segments replace the segment;
     one later in a segment (`task-done … -- bash -c '…'`) is split as well,
     its segments joining the segment.
  4. A segment whose first word is a read or a check (cd cat sed head tail grep
     rg ls wc diff find echo printf export command which type [ [[ test), or a
     loop or case header (for, case, select), matches no row.
  5. A git segment is git; a gh segment is ci for gh pr checks and gh run
     watch|view|list, else git.
  6. Any other segment is tests when a word (quotes and a leading path
     stripped) is bats, pytest, ctest or suite, a .sh, .py or .bash name holding
     suite, or a test file (*.bats, test_*.py), when a word ends tests/run, or
     when it runs npm test, npm run test[:…], cargo test or go test; ci when it
     runs glab ci; devagent when a word is a path ending scripts/<name>, <name> a
     .sh or .py under this plugin's scripts/ tree. Else it is unmatched.
  7. A substitution decides nothing, except that one running gh pr checks or
     gh run … makes the command ci.
  8. A command matching several rows takes the first in table order (tests, ci,
     devagent, git). When a segment is unmatched and the command has not matched
     ci, the call's description, as words (case ignored), makes it tests when it
     holds suite, suites, bats, pytest, ctest, test, tests, mutation, mutations,
     mutant, mutants or matrix; so does a Monitor's when no segment matched a row
     (a Monitor that only reads, such as tailing a suite's log). Otherwise the
     command is other.
The table is a heuristic, with three consequences: a wait shared by parallel
calls goes to the call whose result is written first;
a devagent script path anywhere in a segment that is not a read counts as running it (so
`cp scripts/lib/_toml.py …` is devagent); and a command the table does not know is
other, never guessed. The full report adds a per-step time table under each cost
table, --summary a `<pair> busy by kind: …` line after each time line, and --json
each pair's busy_by_kind_s ({"main": {kind: s}, "subagents": {kind: s}}, all
seven kinds, seconds rounded to 2 decimals; a consumed contract: #1281's
actuals.py will read it) and "steps" (per step: calls, main, subagents, total,
agent_busy_s and busy_by_kind_s).

--since <date-or-time> (#1229) skips a session whose file and every file under
its subagents dir were last written before the anchor minus SINCE_MARGIN_S (one
day, fixed here). A date is 00:00 UTC and a time with no offset is UTC. The
skipped sessions are counted on one stderr line, `cost-report: since <anchor>: N
session(s) not read`, never as `cost-report: skipped`. It needs --issue and
refuses --overhead. The <project>/<Issue-N> pair keeps its calls when nothing
charged to it predates the window; the (no project)/<Issue-N> pair, and projects
named only in a skipped file's dispatch headers (not in config.toml), can shrink,
and a command typed with such a project is charged to the pair in force, which
can be the target pair.
"""

from __future__ import annotations

import argparse
import gzip
import importlib.util
import json
import math
import os
import re
import sys
import uuid
import zlib
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable, Iterable, Iterator

WEIGHTS = {
    "input": 1.0,
    "cache_read": 0.1,
    "cache_write_5m": 1.25,
    "cache_write_1h": 2.0,
    "output": 5.0,
}

# The header next.sh prints before every step (see scripts/next.sh).
DISPATCH = re.compile(r"dispatch: ([\w.-]+)/([\w.-]*\d) — step \d+ \(([\w-]+)\)")
COMMAND = re.compile(
    r"<command-name>/devagent:([\w-]+)</command-name>"
    r"(?:\s*<command-args>([^<]*)</command-args>)?"
)
ISSUE_TOKEN = re.compile(r"(?:^|/)((?:Issue-Fork-|[A-Za-z]+-)\d+)/?$")
# Any word that names an issue: a bare number, or a full id (looser than ISSUE_TOKEN: it takes any letter runs).
ISSUE_WORD = re.compile(r"(?:^|/)(?:[A-Za-z]+-)*[0-9]+/?$")
# A Workflow tool call's result names the run whose agents write
# subagents/workflows/<run>/ (their .meta.json carries no toolUseId).
RUN_ID = re.compile(r"Run ID: (wf_[0-9a-f]{8}-[0-9a-f]{3})")
# pull.sh's one stdout line (commands/pull.md, a machine-read contract).
PULLED = re.compile(r"^pulled (Issue-[A-Za-z-]*[0-9]+)\r?$", re.M)
# Commands whose grammar puts the issue right after the project, so a bare number there names an issue (#1053), see _bare_issue:
# {command: the issue's position when no known project is named}, 1 where <project> is required, else 0.
# test_bare_issue_table_matches_the_argument_hints holds this equal to the commands' argument-hints.
BARE_ISSUE = {
    **dict.fromkeys(("catchup", "park", "resume", "switch"), 1),
    **dict.fromkeys((
        "analyze", "branch", "cleanup", "comments", "commit", "document", "draft", "draftmr", "history", "impact",
        "implement", "improve", "lessonslearned", "mergemr", "mergetoall", "next", "preship", "prune", "quality", "redmr",
        "research", "review", "revise", "scope", "ship", "spike", "tighten", "updatewbs"), 0),
}
# Commands that drive steps rather than being one.
DRIVERS = {"next"}
# A Bash command setting DEVAGENT_PROJECT to a literal value; a $-expansion never matches.
PROJECT_ASSIGN = re.compile(
    r"""(?:^|[\s;&|(])DEVAGENT_PROJECT=(?:"([\w.-]+)"|'([\w.-]+)'|([\w.-]+)(?=$|[\s;&|)]))"""
)
NO_PROJECT = "(no project)"
NO_ISSUE = "(no issue)"
UNASSIGNED = "(unassigned)"
NO_STEP = "(no step)"
START = ((NO_PROJECT, NO_ISSUE), NO_STEP)
# A line holding none of these cannot carry a call, a tool use, a dispatch
# header, a workflow run id, a pulled line or a typed command, so it is never
# parsed. A tool result matters only when it holds a dispatch header, a run id or
# a pulled line, which "dispatch: ", "Run ID: " and "pulled Issue-" already match.
MARKERS = ('"usage"', '"tool_use"', "dispatch: ", "<command-name>", "Run ID: ", "pulled Issue-")
# A subagent file contributes its calls and the agents it launches; a record that launches one carries "usage" too.
SUB_MARKERS = ('"usage"',)
# Under --time every user/assistant record is read: operator and idle records carry no cost marker.
# Both separator styles: Claude Code writes compact JSON, Python's json.dumps does not.
TIME_MARKERS = ('"type":"user"', '"type":"assistant"', '"type": "user"', '"type": "assistant"')
# A hand-back notification names the background task it closes.
TASK_TOOL_USE_ID = re.compile(r"<tool-use-id>([^<]+)</tool-use-id>")
# Tool calls whose work a subagent transcript records.
LAUNCH_TOOLS = ("Agent", "Task", "Workflow")
# Tool calls whose result is the operator's answer: the wait is the operator's, not the agent's.
ASK_TOOLS = ("AskUserQuestion", "ExitPlanMode")
WAITING_MIN_S = 180.0   # a shorter wait for the operator is not recorded (#1343); no TimeRules field: --time prints those
# No-origin user text that is not the operator typing.
NOT_TYPED = ("<task-notification>", "Another Claude session", "<local-command")


# The token classes of a raw count, in WEIGHTS order (#735).
RAW_CLASSES = tuple(WEIGHTS)
# A call whose message.model is absent or not a non-empty string (#735).
NO_MODEL = "(unknown)"


def raw_counts(u: dict) -> tuple:
    """A usage dict's token counts per class, in RAW_CLASSES order.

    Without a 5m/1h split every cache write counts as 5m; a split with one side
    present counts the other as 0.
    """
    writes = u.get("cache_creation_input_tokens") or 0
    split = u.get("cache_creation") or {}
    w1h = split.get("ephemeral_1h_input_tokens")
    w5m = split.get("ephemeral_5m_input_tokens")
    if w1h is None and w5m is None:
        w5m, w1h = writes, 0
    return (
        u.get("input_tokens") or 0,
        u.get("cache_read_input_tokens") or 0,
        w5m or 0,
        w1h or 0,
        u.get("output_tokens") or 0,
    )


def weighted(counts) -> float:
    """The weighted cost of five raw counts in RAW_CLASSES order."""
    total = 0.0
    for k, n in zip(RAW_CLASSES, counts):
        total += WEIGHTS[k] * n
    return total


def call_cost(u: dict) -> float:
    return weighted(raw_counts(u))


def call_model(msg: dict) -> str:
    """The call's message.model, NO_MODEL when it is absent or not a non-empty string.

    Only message.model: a bare "model" also occurs inside Agent tool inputs.
    """
    m = msg.get("model")
    return m if isinstance(m, str) and m else NO_MODEL


def add_raw(into: dict, model: str, counts) -> None:
    """Add one call's (or one raw dict's) counts to a {model: [five counts]} dict."""
    cur = into.setdefault(model, [0] * len(RAW_CLASSES))
    for i, n in enumerate(counts):
        cur[i] += n


def merge_raw(into: dict, other: dict) -> None:
    for model, counts in other.items():
        add_raw(into, model, counts)


def context_size(u: dict) -> int:
    return (
        (u.get("input_tokens") or 0)
        + (u.get("cache_read_input_tokens") or 0)
        + (u.get("cache_creation_input_tokens") or 0)
    )


def session_key(path: Path) -> str:
    """A transcript file's session: the name before the first '.' (S.jsonl, S.jsonl.gz, S.ab12cd.jsonl.gz)."""
    return path.name.split(".", 1)[0]


def _open(path: Path):
    if path.name.endswith(".gz"):
        return gzip.open(path, "rt", encoding="utf-8", errors="replace")
    return open(path, encoding="utf-8", errors="replace")


def _warn(skipped: list | None, path: Path, message: str):
    """Print a skip warning; with skipped (#735), also record (path, message)."""
    print(f"cost-report: {message}", file=sys.stderr)
    if skipped is not None:
        skipped.append((str(path), message))


def load(path: Path, markers: tuple = MARKERS, skipped: list | None = None) -> Iterator[dict]:
    """Yield a transcript's records one at a time.

    A line is parsed only if it holds one of markers; a line that does not
    parse, or parses to anything but an object, is skipped. A .gz whose tail
    is torn (a crash mid-append) yields the records before the tear and warns
    (and, with skipped, records the file).
    """
    with _open(path) as f:
        try:
            for line in f:
                if not any(m in line for m in markers):
                    continue
                try:
                    d = json.loads(line)
                except (ValueError, RecursionError):
                    continue
                if isinstance(d, dict):
                    yield d
        except (EOFError, zlib.error, gzip.BadGzipFile) as e:
            _warn(skipped, path, f"truncated {path} ({e})")


def _project_tables() -> dict[str, dict]:
    """The [project.<name>] tables of ${DA_HOME:-~/.claude/devagent}/config.toml (scripts/lib/paths.sh)."""
    path = Path(os.environ.get("DA_HOME") or Path.home() / ".claude" / "devagent") / "config.toml"
    if not path.is_file():
        return {}
    try:
        spec = importlib.util.spec_from_file_location("_devagent_toml", Path(__file__).with_name("_toml.py"))
        toml = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(toml)
        data = toml._load(path, retry=True)
    except (OSError, ValueError, ImportError) as e:  # unreadable, invalid TOML, or no TOML parser on this Python
        print(f"cost-report: cannot read {path} ({e}); known projects come from dispatch headers only",
              file=sys.stderr)
        return {}
    tables = data.get("project")
    return {k: v for k, v in tables.items() if isinstance(v, dict)} if isinstance(tables, dict) else {}


def known_projects() -> set[str]:
    return set(_project_tables())


_SLASH_DRIVE = re.compile(r"^/([A-Za-z])(/.*)?$")
_DRIVE = re.compile(r"^[A-Za-z]:")


def _norm(path: str) -> str:
    """Spec §8.1's string fallback (#950): \\ to /, /c/... to c:/..., fold only the drive letter, drop trailing /."""
    p = os.path.expanduser(path).replace("\\", "/")
    m = _SLASH_DRIVE.match(p)
    if m:
        p = f"{m.group(1)}:{m.group(2) or '/'}"
    if _DRIVE.match(p):
        p = p[0].lower() + p[1:]
    q = p.rstrip("/")
    if _DRIVE.fullmatch(q):
        return q + "/"
    return q or ("/" if p.startswith("/") else "")


def _under(p: str, r: str) -> bool:
    """Is path p under dir r, per spec §8.1: identity first when both are existing dirs, else _norm's strings."""
    np_, nr = (_norm(p) if p else ""), (_norm(r) if r else "")
    if not np_ or not nr:
        return False
    pp = np_ if os.path.isdir(np_) else p if os.path.isdir(p) else None
    rr = nr if os.path.isdir(nr) else r if os.path.isdir(r) else None
    if pp and rr:
        # Walk physical parents, as hook_path_under does: realpath resolves .. and symlinks on disk.
        try:
            target, cur = os.stat(rr), os.path.realpath(pp)
            for _ in range(64):
                if os.path.samestat(os.stat(cur), target):
                    return True
                up = os.path.dirname(cur)
                if up == cur:
                    return False
                cur = up
        except OSError:
            pass
        return False
    return np_ == nr or np_.startswith(nr if nr.endswith("/") else nr + "/")


def project_dirs(tables: dict[str, dict]) -> list[tuple[str, str]]:
    """(normalised dir, project) for each project's source_dir, worktree_root (default <source_dir>-wt) and devdoc_dir."""
    out: list[tuple[str, str]] = []
    for name, t in tables.items():
        src = t.get("source_dir")
        wt = t.get("worktree_root") or (   # empty reads as unset, as in scripts/lib/trust.sh
            os.path.expanduser(src) + "-wt" if isinstance(src, str) and src else None)
        for v in (src, wt, t.get("devdoc_dir")):
            d = _norm(v) if isinstance(v, str) and v else ""
            if d and (d, name) not in out:
                out.append((d, name))
    return out


def _dir_project(cwd: str, dirs: list[tuple[str, str]], cache: dict) -> str | None:
    """The project whose dir holds cwd, longest dir winning; a tie between two projects is None."""
    if cwd not in cache:
        best, who = -1, set()
        for d, name in dirs:
            if _under(cwd, d):
                if len(d) > best:
                    best, who = len(d), {name}
                elif len(d) == best:
                    who.add(name)
        cache[cwd] = next(iter(who)) if len(who) == 1 else None
    return cache[cwd]


def _text(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(b.get("text", "") for b in content if isinstance(b, dict))
    return ""


def parse_ts(s) -> float | None:
    """A record's ISO-8601 timestamp as epoch seconds; None when missing, unparseable or naive."""
    if not isinstance(s, str):
        return None
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(s)
    except ValueError:
        return None
    return dt.timestamp() if dt.tzinfo is not None else None


# --- Wait kinds (#1167): what a busy interval was, by the call it closes ---------------------------

KINDS = ("model", "tests", "ci", "devagent", "git", "agents", "other")
# A segment whose first word (path-stripped) is a read or a check matches no row.
READS = frozenset({"cd", "cat", "sed", "head", "tail", "grep", "rg", "ls", "wc", "diff", "find", "echo", "printf",
                   "export", "command", "which", "type", "[", "[[", "test"})
# Leading shell keywords skipped; elif, fi, done and esac fill a gap in the issue's list.
KEYWORDS = frozenset({"do", "then", "else", "if", "while", "until", "!", "elif", "fi", "done", "esac"})
# A loop or case header (`for f in tests/*.bats`) matches no row.
LOOP_HEADS = frozenset({"for", "case", "select"})
# Leading wrappers skipped, with how many argument words follow each.
WRAPPERS = {"time": 0, "nohup": 0, "env": 0, "timeout": 1}
TEST_WORDS = frozenset({"bats", "pytest", "ctest", "suite"})
DESC_WORDS = frozenset({"suite", "suites", "bats", "pytest", "ctest", "test", "tests", "mutation", "mutations",
                        "mutant", "mutants", "matrix"})
GH_CI = (("pr", "checks"), ("run", "watch"), ("run", "view"), ("run", "list"))
TEST_FILE = re.compile(r"(?:.+\.bats|test_.+\.py)\Z")
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=")
NPM_TEST = re.compile(r"test(?::.*)?\Z")
# How deep a `bash -c` string inside a `bash -c` string is still split.
_INNER_DEPTH = 4


class _Ctx:
    """One tokenizer context: the command itself, a $(…) or a backtick substitution."""
    __slots__ = ("kind", "segments", "words", "buf", "started", "dq", "depth", "start")

    def __init__(self, kind: str, start: int = 0):
        self.kind, self.start = kind, start
        self.segments: list[list[str]] = []
        self.words: list[str] = []
        self.buf: list[str] = []
        self.started = self.dq = False
        self.depth = 0

    def end_word(self):
        if self.buf or self.started:
            self.words.append("".join(self.buf))
        self.buf, self.started = [], False

    def end_segment(self):
        self.end_word()
        if self.words:
            self.segments.append(self.words)
        self.words = []


_DELIM_END = frozenset(" \t\r\n;|&()<>")
# Runs _scan copies whole: no character any branch treats specially, unquoted or inside "…".
_PLAIN = re.compile(r"[^ \t\r\n;|&()<>'\"$`#\\]+")
_PLAIN_DQ = re.compile(r'[^"$`\\]+')


def _heredoc(s: str, i: int) -> tuple[int, str, bool]:
    """At s[i:] == '<<' (not '<<<'): (index after the delimiter, delimiter, strip leading tabs)."""
    n, j = len(s), i + 2
    strip = j < n and s[j] == "-"
    j += strip
    while j < n and s[j] in " \t":
        j += 1
    if j < n and s[j] in "'\"":
        k = s.find(s[j], j + 1)
        k = n if k < 0 else k
        return k + 1, s[j + 1:k], strip
    k = j
    while k < n and s[k] not in _DELIM_END:
        k += 1
    return k, s[j:k].replace("\\", ""), strip


def _skip_bodies(s: str, i: int, pending: list) -> int:
    """Skip the here-document bodies opened on the line just ended; i starts the next line."""
    n = len(s)
    for delim, strip in pending:
        while i < n:
            j = s.find("\n", i)
            end = n if j < 0 else j
            line = s[i:end].rstrip("\r")
            i = n if j < 0 else j + 1
            if (line.lstrip("\t") if strip else line) == delim:
                break
    pending.clear()
    return i


def _scan(command: str, powershell: bool = False):
    """One pass over a command: (segments, top-level substitution spans, every substitution's segments).

    Quotes are respected; $(…) (nesting counted) and backticks, inside "…" too, are cut out and leave
    the word `$()`; a here-document body is skipped, one opened inside a $(…) as well; backslash-newline
    joins lines; an unquoted `#` starting a word comments to end of line. Segments split on unquoted
    &&, ||, &, ;, |, newline, ( and ). With powershell, a backslash is literal, a backtick escapes the
    next character and only $(…) substitutes. Linear in the command's length: an explicit stack, no
    regex over the whole command.
    """
    s, n = command, len(command)
    root = _Ctx("top")
    stack = [root]
    pending: list = []
    spans: list[tuple[int, int]] = []
    sub_segments: list[list[str]] = []
    esc = "`" if powershell else "\\"

    def push(kind: str, start: int):
        ctx.buf.append("$()")
        ctx.started = True
        stack.append(_Ctx(kind, start))

    def pop(end: int):
        child = stack.pop()
        child.end_segment()
        sub_segments.extend(child.segments)
        if len(stack) == 1:
            spans.append((child.start, end))

    i = 0
    while i < n:
        ctx = stack[-1]
        c = s[i]
        if ctx.dq:
            if c == '"':
                ctx.dq = False
                i += 1
            elif c == esc and i + 1 < n:
                nxt = s[i + 1]
                if powershell or nxt in '"\\$`':
                    ctx.buf.append(nxt)
                elif nxt != "\n":
                    ctx.buf += (c, nxt)
                i += 2
            elif c == "$" and s.startswith("(", i + 1):
                push("sub", i + 2)
                i += 2
            elif c == "`" and not powershell:
                push("bt", i + 1)
                i += 1
            else:
                m = _PLAIN_DQ.match(s, i)
                ctx.buf.append(m.group() if m else c)
                i = m.end() if m else i + 1
            continue
        if ctx.kind == "bt" and c == "`":
            pop(i)
            i += 1
        elif c == esc:
            if i + 1 < n and s[i + 1] != "\n":
                ctx.buf.append(s[i + 1])
                ctx.started = True
            i += 2
        elif c == "'":
            k = s.find("'", i + 1)
            k = n if k < 0 else k
            ctx.buf.append(s[i + 1:k])
            ctx.started = True
            i = k + 1
        elif c == '"':
            ctx.dq = ctx.started = True
            i += 1
        elif c == "$" and s.startswith("(", i + 1):
            push("sub", i + 2)
            i += 2
        elif c == "`":   # bash only: in PowerShell the backtick is esc, handled above
            push("bt", i + 1)
            i += 1
        elif c == "#" and not ctx.buf and not ctx.started:
            k = s.find("\n", i)
            i = n if k < 0 else k
        elif c in " \t\r":
            ctx.end_word()
            i += 1
        elif c == "\n":
            ctx.end_segment()
            i = _skip_bodies(s, i + 1, pending) if pending else i + 1
        elif c in ";|":
            ctx.end_segment()
            i += 1
        elif c == "&":
            if (ctx.buf and ctx.buf[-1] in ("<", ">")) or s.startswith(">", i + 1):
                ctx.buf.append(c)
            else:
                ctx.end_segment()
            i += 1
        elif c == "(":
            if ctx.kind == "sub":
                ctx.depth += 1
            ctx.end_segment()
            i += 1
        elif c == ")":
            if ctx.kind == "sub" and ctx.depth == 0:
                pop(i)
            else:
                ctx.depth = max(0, ctx.depth - 1)
                ctx.end_segment()
            i += 1
        elif c == "<" and s.startswith("<<", i) and not s.startswith("<<<", i):
            ctx.end_word()
            i, delim, strip = _heredoc(s, i)
            if delim:
                pending.append((delim, strip))
        elif c == "<" and s.startswith("<<<", i):
            ctx.buf.append("<<<")
            i += 3
        else:
            m = _PLAIN.match(s, i)
            ctx.buf.append(m.group() if m else c)
            i = m.end() if m else i + 1
    while len(stack) > 1:
        pop(n)
    root.end_segment()
    return root.segments, spans, sub_segments


def _split(command: str, powershell: bool = False) -> tuple[list[list[str]], list[str]]:
    """(segments, the top-level substitutions' text): _scan's segments, each a list of unquoted words."""
    segments, spans, _ = _scan(command, powershell)
    return segments, [command[a:b] for a, b in spans]


_SCRIPTS: frozenset[str] | None = None


def _devagent_scripts() -> frozenset[str]:
    """Each *.sh and *.py under this plugin's scripts/ dir, as its path relative to that dir (next.sh, lib/_toml.py)."""
    global _SCRIPTS
    if _SCRIPTS is None:
        root = Path(__file__).resolve().parents[1]
        _SCRIPTS = frozenset(p.relative_to(root).as_posix() for pat in ("*.sh", "*.py") for p in root.rglob(pat))
    return _SCRIPTS


def _base(word: str) -> str:
    """A word with any leading path stripped, on / and on \\."""
    return word.replace("\\", "/").rsplit("/", 1)[-1]


def _lead(seg: list[str]) -> list[str]:
    """A segment with its leading assignments, shell keywords and wrappers (and their arguments) skipped."""
    i = 0
    while i < len(seg):
        w = seg[i]
        if ASSIGNMENT.match(w) or w in KEYWORDS:
            i += 1
        elif w in WRAPPERS:
            i += 1 + WRAPPERS[w]
        else:
            break
    return seg[i:]


def _expand(seg: list[str], depth: int, out: list, subs: list):
    """Rules 2-3: skip leading words; a `bash -c|-lc` string (also after `wsl.exe -e` or
    `wsl.exe -d <distro> --`) is split and its segments replace this one. A `bash -c|-lc` string
    later in a segment (`task-done … -- bash -c '…'`) is split too, its segments joining this one."""
    while True:
        seg = _lead(seg)
        if not seg:
            return
        head = _base(seg[0])
        if head == "wsl.exe" and len(seg) > 1 and seg[1] == "-e":
            seg = seg[2:]
        elif head == "wsl.exe" and len(seg) > 3 and seg[1] == "-d" and seg[3] == "--":
            seg = seg[4:]
        elif head == "bash" and len(seg) > 2 and seg[1] in ("-c", "-lc") and depth < _INNER_DEPTH:
            _expand_string(seg[2], depth, out, subs)
            return
        else:
            out.append(seg)
            if depth < _INNER_DEPTH:
                for k in range(1, len(seg) - 2):
                    if _base(seg[k]) == "bash" and seg[k + 1] in ("-c", "-lc"):
                        _expand_string(seg[k + 2], depth, out, subs)
            return


def _expand_string(command: str, depth: int, out: list, subs: list):
    """A `bash -c` string's segments, expanded one level deeper; its substitutions join subs."""
    inner, _, inner_subs = _scan(command)
    subs.extend(inner_subs)
    for seg in inner:
        _expand(seg, depth + 1, out, subs)


def _devagent_path(word: str) -> bool:
    """A word whose suffix, starting the word or right after a /, is scripts/<a devagent script>."""
    w = word.replace("\\", "/")
    scripts = _devagent_scripts()
    i = w.find("scripts/")
    while i >= 0:
        if (i == 0 or w[i - 1] == "/") and w[i + 8:] in scripts:
            return True
        i = w.find("scripts/", i + 1)
    return False


def _segment_kinds(seg: list[str]) -> set[str] | None:
    """Rules 4-6 for one expanded segment: None for a read or check, else the kinds it matches (empty: unmatched)."""
    head = _base(seg[0])
    if head in READS or head in LOOP_HEADS:
        return None
    if head == "git":
        return {"git"}
    if head == "gh":
        return {"ci" if tuple(seg[1:3]) in GH_CI else "git"}
    base = [_base(w) for w in seg]
    kinds = set()
    for k, (w, b) in enumerate(zip(seg, base)):
        nxt = base[k + 1] if k + 1 < len(base) else None
        if (b in TEST_WORDS or (b.endswith((".sh", ".py", ".bash")) and "suite" in b) or w.endswith("tests/run")
                or TEST_FILE.match(b) or (b in ("npm", "cargo", "go") and nxt == "test")
                or (b == "npm" and nxt == "run" and k + 2 < len(base) and NPM_TEST.match(base[k + 2]))):
            kinds.add("tests")
        if b == "glab" and nxt == "ci":
            kinds.add("ci")
        if _devagent_path(w):
            kinds.add("devagent")
    return kinds


def command_kind(command: str, description: str, powershell: bool = False, monitor: bool = False) -> str:
    """The kind of a Bash, PowerShell or Monitor command: tests, ci, devagent, git or other (the issue's rules)."""
    segments, _, sub_segments = _scan(command, powershell)
    expanded: list[list[str]] = []
    for seg in segments:
        _expand(seg, 0, expanded, sub_segments)
    matched: set[str] = set()
    unmatched = False
    for seg in expanded:
        kinds = _segment_kinds(seg)
        if kinds is not None:
            matched |= kinds
            unmatched = unmatched or not kinds
    for seg in sub_segments:
        seg = _lead(seg)
        if len(seg) > 1 and _base(seg[0]) == "gh" and (seg[1] == "run" or tuple(seg[1:3]) == ("pr", "checks")):
            matched.add("ci")
    if ((unmatched or (monitor and not matched)) and "ci" not in matched
            and DESC_WORDS.intersection(re.findall(r"\w+", description.lower()))):
        matched.add("tests")
    return next((k for k in ("tests", "ci", "devagent", "git") if k in matched), "other")


def _pull_projects(command: str) -> set[str]:
    """The project argument of every pull.sh the command runs (#891). A shape it does not read (such as ssh, sudo,
    `{ …; }`, bash -x, exec, a redirect before the project) gives nothing, so the typed key stands."""
    segments, _, sub_segments = _scan(command)
    expanded: list[list[str]] = []
    for seg in segments:
        _expand(seg, 0, expanded, sub_segments)
    for seg in sub_segments:   # now with the substitutions inside a bash -c string
        _expand(seg, 0, expanded, [])
    out = set()
    for seg in expanded:
        if _base(seg[0]) in ("bash", "sh"):
            seg = seg[1:]
        if len(seg) > 1 and _base(seg[0]) == "pull.sh":
            out.add(seg[1])
    return out


def _pulled_id(d: dict, block: dict) -> str | None:
    """The id of the one pulled line in a pull's tool result, or None with none or several.

    A Bash call made through the REPL tool has an empty content; its output is the record's toolUseResult.stdout.
    """
    text = _text(block.get("content"))
    if not text:
        result = d.get("toolUseResult")
        text = result.get("stdout") if isinstance(result, dict) else None
    hits = PULLED.findall(text) if isinstance(text, str) else []
    return hits[0] if len(hits) == 1 else None


def kind_slot(kind: str, main: bool) -> int:
    """A kind's index in a kinds list: two per kind, main session first, then subagent."""
    return 2 * KINDS.index(kind) + (0 if main else 1)


def kind_total(kinds: list, kind: str) -> float:
    """A kind's seconds in a kinds list, main session and subagent added."""
    return kinds[kind_slot(kind, True)] + kinds[kind_slot(kind, False)]


def call_kind(name, inp: dict, calls: dict, tasks: dict) -> str:
    """A tool call's kind: Bash, PowerShell and Monitor by their command; agent launches and SendMessage
    are agents; a TaskOutput takes the kind of the task it names; anything else is other."""
    if name in ("Bash", "PowerShell", "Monitor"):
        command = inp.get("command")
        if not command:   # a Monitor watching a WebSocket (ws) has no command
            return "other"
        return command_kind(str(command), str(inp.get("description", "")), powershell=(name == "PowerShell"),
                            monitor=(name == "Monitor"))
    if name in LAUNCH_TOOLS or name == "SendMessage":
        return "agents"
    if name == "TaskOutput":
        tid = inp.get("task_id")   # recorded before validation, so it may be any JSON value
        return calls.get(tasks.get(tid), "other") if isinstance(tid, str) else "other"
    return "other"


# A hand-back's background task, and the results that name one (#1167).
TASK_ID = re.compile(r"<task-id>([^<]+)</task-id>")
BG_ID = re.compile(r"running in background with ID: (\w+)")
AGENT_ID = re.compile(r"agentId: (\w+)")
TASK_NAMED = {"Monitor": re.compile(r"Monitor started \(task ([^,\s)]+)"), "Bash": BG_ID, "PowerShell": BG_ID,
              "Agent": AGENT_ID, "Task": AGENT_ID}


class TimeRules:
    """The three time-rule parameters, in seconds."""
    __slots__ = ("idle_gap", "tool_gap", "attention_cap")

    def __init__(self, idle_gap: float = 300.0, tool_gap: float = 3600.0, attention_cap: float = 900.0):
        self.idle_gap, self.tool_gap, self.attention_cap = float(idle_gap), float(tool_gap), float(attention_cap)

    def rule_line(self) -> str:
        return (f"time rule: idle_gap {self.idle_gap / 60:g}m, tool_gap {self.tool_gap / 60:g}m, "
                f"attention_cap {self.attention_cap / 60:g}m")

    def as_json(self) -> dict:
        return {"attention_cap_s": round(self.attention_cap, 2), "idle_gap_s": round(self.idle_gap, 2),
                "tool_gap_s": round(self.tool_gap, 2)}


class StepTime:
    """Busy seconds and seconds per kind_slot() (#1167), which sum to busy: one (pair, step)'s, or TimeAcc's."""
    __slots__ = ("busy", "kinds")

    def __init__(self):
        self.busy = 0.0
        self.kinds = [0.0] * (2 * len(KINDS))

    def merge(self, other: StepTime):
        self.busy += other.busy
        for i, x in enumerate(other.kinds):
            self.kinds[i] += x

    def add(self, start: float, end: float, slot: int):
        if end > start:
            self.busy += end - start
            self.kinds[slot] += end - start


class TimeAcc(StepTime):
    """Agent and operator time charged to one pair (or one bucket of a transcript).

    spans: busy intervals as (start, end), a contiguous busy run kept as one span.
    linked_waits: [(closing tool_use id, start, end)], busy waits on a launched
    agent; collect() adds one only when no subagent file under that id was read or
    skipped as unprinted.
    waits: a main session's waits for the operator as (start, end) (#1343).
    """
    __slots__ = ("spans", "operator", "events", "returns", "fallback", "linked_waits", "waits")

    def __init__(self):
        super().__init__()
        self.spans, self.linked_waits, self.waits = [], [], []
        self.operator = 0.0
        self.events = self.returns = self.fallback = 0

    def add_busy(self, start: float, end: float, slot: int):
        if end <= start:
            return
        self.add(start, end, slot)
        if self.spans and self.spans[-1][1] == start:
            self.spans[-1] = (self.spans[-1][0], end)
        else:
            self.spans.append((start, end))

    def merge(self, other: TimeAcc):
        super().merge(other)
        self.spans.extend(other.spans)
        self.operator += other.operator
        self.events += other.events
        self.returns += other.returns
        self.fallback += other.fallback

    def wall(self) -> float:
        """The length of the union of the busy spans."""
        total, end = 0.0, None
        for s, e in sorted(self.spans):
            if end is None or s > end:
                total, end = total + e - s, e
            elif e > end:
                total, end = total + e - end, e
        return total


def joined(spans: Iterable[tuple[float, float]]) -> list[tuple[float, float]]:
    """The union of the spans in order; those that touch or overlap become one."""
    out: list[tuple[float, float]] = []
    for s, e in sorted(spans):
        if out and s <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], e))
        else:
            out.append((s, e))
    return out


def _typed_text(content) -> str | None:
    """A user record's text when it holds no tool_result: the string, or the first text block."""
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return None
    text = None
    for b in content:
        if not isinstance(b, dict):
            continue
        if b.get("type") == "tool_result":
            return None
        if text is None and b.get("type") == "text":
            text = b.get("text") if isinstance(b.get("text"), str) else ""
    return text


def _content(d: dict):
    msg = d.get("message")
    return msg.get("content") if isinstance(msg, dict) else None


def injected(d: dict) -> bool:
    """A user record the client wrote (meta, compaction, local-command output): invisible to the time rules."""
    if d.get("type") != "user":
        return False
    if d.get("isMeta") or d.get("isCompactSummary") or d.get("isVisibleInTranscriptOnly"):
        return True
    text = _typed_text(_content(d))
    return text is not None and text.startswith("<local-command")


def operator_kind(d: dict) -> str | None:
    """For a main-session user record: "human", "permission", "fallback" (a no-origin typed message) or None."""
    origin = d.get("origin")
    if isinstance(origin, dict) and origin.get("kind") == "human":
        return "human"
    decision = d.get("permissionDecision")
    if isinstance(decision, dict) and decision.get("source") == "user_temporary":
        return "permission"
    if "origin" in d:
        return None
    text = _typed_text(_content(d))
    return "fallback" if text is not None and not text.startswith(NOT_TYPED) else None


class Clock:
    """The time rules over one transcript's records, in file order: the one place they live.

    tick() takes each user/assistant record with a parsed time t (the caller
    drops injected() records and any without a time). The interval from the
    previous record P to this one is agent time when it is a wait (this record
    answers a pending tool_use, or is a hand-back notification) no longer than
    tool_gap, or otherwise no longer than idle_gap, all or nothing; an interval
    ending in an operator event is never agent time. Operator events (main
    sessions only; operator_kind(), or the answer to an ASK_TOOLS prompt) add their latency when it is at most attention_cap, else
    count a return after absence; a typed message whose P is not an end_turn
    was queued while the agent worked and adds 0. A record whose uuid was
    already seen in any file adds nothing but still becomes P.

    Each busy interval also gets a kind (#1167), decided before this record's own
    tool_uses are registered: an assistant record is model; a wait takes the kind of
    the call it closes (calls), a hand-back with no known <tool-use-id> that of the
    call whose result named its <task-id> (tasks; this sets only the kind, never a
    linked wait); anything else is other. last_call is the call the last busy
    interval's kind came from, else None; nothing in this repository reads it, but
    #1167's evidence script (waits.py) does, to list the largest waits per kind.

    An operator event also ends a wait for the operator (#1343), kept when it lasts
    WAITING_MIN_S, on the TimeAcc of the pair in force at its start. It starts:
      - for the answer to an ASK_TOOLS prompt, at the prompt's record, or at the last
        operator event when that is later;
      - for any other permission, at P: when a prompt appeared after a parallel
        call's run is not recorded, so that run is not counted as waiting;
      - for a typed message, at P when P is an end_turn; else, while prompts are open
        (an interrupt), at the earliest open one's start as above. It closes them:
        a later answer to one ends no wait.
    """
    __slots__ = ("rules", "main", "uuids", "added", "pending", "launched", "asks", "prev",
                 "calls", "namers", "tasks", "last_call", "last_op")

    def __init__(self, rules: TimeRules, main: bool, uuids: set, added: set | None = None):
        # uuids: those read in other files; added: where this file's new ones go (default: uuids itself).
        self.rules, self.main, self.uuids = rules, main, uuids
        self.added = uuids if added is None else added
        self.pending: set = set()     # tool_use ids not yet answered
        self.launched: set = set()    # tool_use ids of agent launches
        self.asks: dict = {}          # tool_use id of an ASK_TOOLS prompt -> (t, its TimeAcc), None once closed
        self.prev = None              # (t, P is an end_turn assistant record, its TimeAcc; None for a user record)
        self.calls: dict = {}         # tool_use id -> kind
        self.namers: dict = {}        # tool_use id -> the regex its result names a task id with
        self.tasks: dict = {}         # task id -> the tool_use id whose result named it
        self.last_call = None
        self.last_op = None           # the last operator event's t

    def _wait(self, op: str, closing: str | None, t: float, acc: TimeAcc):
        """Record the wait that operator event op ends at t, if any (the class docstring has the rules)."""
        p = self.prev
        if closing in self.asks:
            start = self.asks[closing]
        elif op == "permission" or (p is not None and p[1]):
            # A user record can move the pair, so a wait that starts at one belongs to the bucket open now.
            start = None if p is None else (p[0], p[2] or acc)
        else:
            start = min((a for a in self.asks.values() if a), key=lambda a: a[0], default=None)
        if start is None:
            return
        begin, owner = start
        if self.last_op is not None:
            begin = max(begin, self.last_op)
        if t - begin >= WAITING_MIN_S:
            owner.waits.append((begin, t))

    def tick(self, d: dict, t: float, acc: TimeAcc):
        kind = d.get("type")
        msg = d.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        blocks = content if isinstance(content, list) else ()
        dup = False
        u = d.get("uuid")
        if isinstance(u, str) and u:
            try:
                key = uuid.UUID(u).bytes
            except ValueError:
                key = u
            dup = key in self.uuids or key in self.added
            if not dup:
                self.added.add(key)
        results = [b.get("tool_use_id") for b in blocks
                   if isinstance(b, dict) and b.get("type") == "tool_result"] if kind == "user" else []
        closing = next((r for r in results if r in self.pending), None)
        wait = closing is not None
        source = closing
        origin = d.get("origin")
        if not wait and isinstance(origin, dict) and origin.get("kind") == "task-notification":
            wait = True
            text = _text(content)
            m = TASK_TOOL_USE_ID.search(text)
            closing = m.group(1) if m else None
            source = closing
            if source not in self.calls:
                m = TASK_ID.search(text)
                source = self.tasks.get(m.group(1)) if m else None
        if kind == "assistant":
            source, wkind = None, "model"
        else:
            wkind = self.calls.get(source) if wait else None
            if wkind is None:
                source, wkind = None, "other"
        op = operator_kind(d) if self.main and kind == "user" else None
        if op is None and self.main and closing in self.asks:
            op = "permission"
        p = self.prev
        if not dup and p is not None:
            gap = t - p[0]
            if not op and 0 <= gap <= (self.rules.tool_gap if wait else self.rules.idle_gap):
                if wait and closing in self.launched:
                    acc.linked_waits.append((closing, p[0], t))
                else:
                    acc.add_busy(p[0], t, kind_slot(wkind, self.main))
                    self.last_call = source
        if not dup and op:
            acc.events += 1
            if op == "fallback":
                acc.fallback += 1
            if p is not None and (op == "permission" or p[1]):
                gap = max(0.0, t - p[0])
                if gap <= self.rules.attention_cap:
                    acc.operator += gap
                else:
                    acc.returns += 1
            self._wait(op, closing, t, acc)
        if op:
            self.last_op = t
            if op != "permission":
                self.asks = dict.fromkeys(self.asks)
        if kind == "assistant":
            for b in blocks:
                if isinstance(b, dict) and b.get("type") == "tool_use":
                    tid, name = b.get("id"), b.get("name")
                    inp = b.get("input") if isinstance(b.get("input"), dict) else {}
                    self.pending.add(tid)
                    self.calls[tid] = call_kind(name, inp, self.calls, self.tasks)
                    if name in TASK_NAMED and (name not in ("Bash", "PowerShell") or inp.get("run_in_background")):
                        self.namers[tid] = TASK_NAMED[name]
                    if name in LAUNCH_TOOLS:
                        self.launched.add(tid)
                    elif name in ASK_TOOLS:
                        self.asks[tid] = (t, acc)
        else:
            self.pending.difference_update(results)
            self.asks.update((r, None) for r in results if r in self.asks)
            if self.namers:
                for b in blocks:
                    if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("tool_use_id") in self.namers:
                        rx = self.namers.pop(b.get("tool_use_id"))
                        m = rx.search(_text(b.get("content")))
                        if m:
                            self.tasks.setdefault(m.group(1), b.get("tool_use_id"))
        ended = kind == "assistant" and isinstance(msg, dict) and msg.get("stop_reason") == "end_turn"
        self.prev = (t, ended, acc if kind == "assistant" else None)


class Timing:
    """The rules plus the record uuids seen across every file collect() reads."""
    __slots__ = ("rules", "uuids")

    def __init__(self, rules: TimeRules):
        self.rules, self.uuids = rules, set()

    def clock(self, main: bool, added: set | None = None) -> Clock:
        return Clock(self.rules, main, self.uuids, added)


def _timed(d: dict) -> float | None:
    """A record's time when the time rules see it: a non-injected user/assistant record with a parsed timestamp."""
    if d.get("type") not in ("user", "assistant") or injected(d):
        return None
    return parse_ts(d.get("timestamp"))


class Row:
    """raw: {model: [five counts in RAW_CLASSES order]}, main and subagent calls together (#735)."""
    __slots__ = ("calls", "peak", "main", "sub", "raw")

    def __init__(self):
        self.calls, self.peak, self.main, self.sub = 0, 0, 0.0, 0.0
        self.raw: dict[str, list[int]] = {}

    def add(self, calls: int, peak: int, main: float, raw: dict | None = None):
        self.calls += calls
        self.peak = max(self.peak, peak)
        self.main += main
        if raw:
            merge_raw(self.raw, raw)

    def add_sub(self, cost: float, raw: dict):
        self.sub += cost
        merge_raw(self.raw, raw)


class Tape:
    """One session reduced to the events that move the pair or the step, with the calls between them bucketed.

    events: ("dispatch", project, issue, step) | ("typed", name, args) | ("skill", step)
            | ("typed", "pull", args, id): a typed pull whose result printed `pulled <id>` (#891)
            | ("launch", tool_use_id, cwd) | ("calls", Row, cwd) | ("hint", (project, ...))
            | ("time", TimeAcc)
            cwd is the record's cwd (None when absent); a calls bucket holds one cwd. A
            "hint" is the literal DEVAGENT_PROJECT values one Bash command assigns.
    dispatched: every project a next.sh dispatch header named (all hits, not only the last).
    subs: [(toolUseId, cost, fresh, cwd, raw)], one per subagent file with usage; fresh is
          False when every one of its message ids was already counted elsewhere; cwd is
          the file's first record cwd (None when none has one); raw is the fresh calls'
          {model: counts} (#735).
    session: the first sessionId in the file, else its session key.
    runs: {workflow run id: the Workflow tool_use id whose result named it} (first wins).
    A "time" event (under --time) holds the time of the records ticked before the
    next pair-moving event: each record's time goes to the pair in force BEFORE
    the record's own events.
    sub_time: [(toolUseId, TimeAcc)], one per subagent file read, under --time.
    nested: [(toolUseId, [launch ids])], one per subagent file read that launches an agent (#1053); _nest() uses it.
    pending: [(path, toolUseId, copy key)], the subagent files listed but not yet read
             (scan_session(defer=True)); collect() reads or skips each.
    """
    __slots__ = ("events", "dispatched", "subs", "session", "runs", "sub_time", "nested", "pending")

    def __init__(self):
        self.events, self.dispatched, self.subs = [], set(), []
        self.session, self.runs = None, {}
        self.sub_time = []
        self.nested: list[tuple[str | None, list[str]]] = []
        self.pending: list[tuple[Path, str | None, tuple[str, str]]] = []


def scan(records: Iterable[dict], seen: set[str], timing: Timing | None = None) -> Tape:
    """One forward pass over a session's records in file order; no record outlives its own turn.

    seen holds the message ids counted in files read before this one: such a
    call adds nothing, but still opens a calls bucket so the pair records the
    session. A repeat within this file is skipped outright, as before. With
    timing, each timed record ticks the session's Clock before its own events.
    """
    tape = Tape()
    ev = tape.events
    next_calls: set[str] = set()
    workflow_calls: set[str] = set()
    pull_calls: dict[str, set[str]] = {}   # {Bash tool_use id: the projects its pull.sh runs name}
    open_pull = None    # (event indexes, args, "-N") of the last typed pull with no pulled line yet (#891)
    local: set[str] = set()
    clock = timing.clock(main=True) if timing else None
    row = tacc = None   # the open calls and time buckets; a pair-moving event closes both
    row_cwd = None      # the open calls bucket's cwd; a new cwd opens a new bucket

    def move(e):
        nonlocal row, tacc
        ev.append(e)
        row = tacc = None

    for d in records:
        if tape.session is None and isinstance(d.get("sessionId"), str) and d["sessionId"]:
            tape.session = d["sessionId"]
        if clock is not None:
            t = _timed(d)
            if t is not None:
                if tacc is None:
                    tacc = TimeAcc()
                    ev.append(("time", tacc))
                clock.tick(d, t, tacc)
        kind, msg = d.get("type"), d.get("message") or {}
        if not isinstance(msg, dict):
            continue
        cwd = d.get("cwd") if isinstance(d.get("cwd"), str) else None
        if kind == "user":
            content = msg.get("content")
            blocks = [{"type": "text", "text": content}] if isinstance(content, str) else content or []
            for b in blocks:
                if not isinstance(b, dict):
                    continue
                if b.get("type") == "text":
                    m = COMMAND.search(b.get("text", ""))
                    if m:
                        name, args = m.group(1), tuple((m.group(2) or "").split())
                        issue = _pull_issue(args) if name == "pull" else None
                        if issue is not None:
                            # the same pull typed again (after a failure) keeps its earlier attempts
                            tries = open_pull[0] if open_pull and open_pull[1] == args else []
                            open_pull = ([*tries, len(ev)], args, issue[issue.rindex("-"):])
                        move(("typed", name, args))
                    continue
                if b.get("type") != "tool_result":
                    continue
                tid = b.get("tool_use_id")
                if open_pull and tid in pull_calls:   # beside the chain below: one command can run pull.sh and next.sh
                    tries, args, suffix = open_pull
                    pulled = _pulled_id(d, b)
                    if pulled and args[0] in pull_calls[tid] and pulled.endswith(suffix):
                        for i in tries:
                            ev[i] = ("typed", "pull", args, pulled)   # in place: no pair moves here
                        open_pull = None
                if tid in next_calls:
                    hits = DISPATCH.findall(_text(b.get("content")))
                    if hits:
                        tape.dispatched.update(h[0] for h in hits)
                        move(("dispatch", *hits[-1]))
                        project, issue, _ = hits[-1]
                        if open_pull and project == open_pull[1][0] and issue.endswith(open_pull[2]):
                            open_pull = None   # ends the wait; the typed key stands, even if the ids differ
                elif tid in workflow_calls:
                    for run in RUN_ID.findall(_text(b.get("content"))):
                        tape.runs.setdefault(run, tid)
        elif kind == "assistant":
            for b in msg.get("content") or []:
                if not isinstance(b, dict) or b.get("type") != "tool_use":
                    continue
                name, inp = b.get("name"), b.get("input")
                if not isinstance(inp, dict):
                    inp = {}
                if name == "Bash":
                    cmd = str(inp.get("command", ""))
                    if "next.sh" in cmd:
                        next_calls.add(b.get("id"))
                    if open_pull and "pull.sh" in cmd:
                        pull_calls[b.get("id")] = _pull_projects(cmd)
                    values = _assigned_projects(cmd)   # one command can be both a dispatch and a hint
                    if values:
                        move(("hint", values))
                elif name == "Skill":
                    s = str(inp.get("skill", ""))
                    if s.startswith("devagent:"):
                        n = s.split(":", 1)[1]
                        if n not in DRIVERS and not n.startswith("core-"):
                            move(("skill", n))
                elif name in LAUNCH_TOOLS:
                    move(("launch", b.get("id"), cwd))
                    if name == "Workflow":
                        workflow_calls.add(b.get("id"))
            mid, usage = msg.get("id"), msg.get("usage")
            if mid and isinstance(usage, dict) and usage and mid not in local:
                local.add(mid)
                if row is None or cwd != row_cwd:
                    row, row_cwd = Row(), cwd
                    ev.append(("calls", row, cwd))
                if mid not in seen:
                    seen.add(mid)
                    # raw is added only here and at the subagent fresh list, beside cost (#735).
                    counts = raw_counts(usage)
                    row.add(1, context_size(usage), weighted(counts))
                    add_raw(row.raw, call_model(msg), counts)
    return tape


def _skipped(path: Path, e: OSError, skipped: list | None = None):
    _warn(skipped, path, f"skipped {path} ({e})")


def _stat_mtime(path: Path) -> float | None:
    try:
        return os.stat(path).st_mtime
    except OSError:
        return None


def _subagent_dir(path: Path) -> Path:
    """Where a session file's subagent files live: <dir>/<session>/subagents."""
    return path.parent / session_key(path) / "subagents"


def _raise(e: OSError):
    raise e


def _written_before(path: Path, cutoff: float, top_mtime: float | None) -> bool:
    """True only when path (last written at top_mtime) and every file under its subagents dir
    were last written before cutoff (#1229). An unknown top_mtime, or any stat or listing error,
    is False: a session of unknown age is read."""
    if top_mtime is None or top_mtime >= cutoff:
        return False
    try:
        base = _subagent_dir(path)
        try:
            os.stat(base)
        except FileNotFoundError:
            return True
        for root, _, names in os.walk(base, onerror=_raise):
            for name in names:
                # os.stat, never DirEntry.stat(): its Windows data can be stale.
                if os.stat(os.path.join(root, name)).st_mtime >= cutoff:
                    return False
        return True
    except OSError:
        return False


def _transcripts(paths: Iterable[Path]) -> list[Path]:
    """The .jsonl and .jsonl.gz files among paths (one glob of <pattern>.jsonl* feeds this), sorted."""
    return sorted(p for p in paths if p.name.endswith((".jsonl", ".jsonl.gz")))


def _sub_files(path: Path, tape: Tape) -> list[tuple[Path, str | None, tuple[str, str]]]:
    """A session's subagent files as [(path, launch id, copy key)], in read order; no .jsonl is opened.

    The launch id is the .meta.json toolUseId (None when the meta cannot be read, is not an
    object, or its toolUseId is not a string), else for a workflow agent the run map's Workflow tool_use id (tape.runs). The copy
    key is (session key of path, session key of the agent file): every copy of one subagent
    transcript, live or archived, has the same one.
    """
    key = session_key(path)
    out = []
    for sub in _transcripts(_subagent_dir(path).rglob("agent-*.jsonl*")):
        sub_key = session_key(sub)
        try:
            meta = json.loads((sub.parent / f"{sub_key}.meta.json").read_text(encoding="utf-8"))
        except (OSError, ValueError, RecursionError):
            meta = {}
        tool_use_id = meta.get("toolUseId") if isinstance(meta, dict) else None
        if not isinstance(tool_use_id, str):   # a list or object id would sink the copy grouping
            tool_use_id = None
        if tool_use_id is None and sub.parent.parent.name == "workflows":
            tool_use_id = tape.runs.get(sub.parent.name)
        out.append((sub, tool_use_id, (key, sub_key)))
    return out


def _read_sub(sub: Path, tool_use_id: str | None, tape: Tape, seen: set[str], timing: Timing | None = None,
              skipped: list | None = None) -> None:
    """Sum one subagent file into tape (last usage per message id wins) and note the agents it launches;
    an unreadable file adds nothing."""
    last: dict[str, tuple[dict, str]] = {}   # message id -> (usage, model), last wins
    sub_cwd = None
    launched: list[str] = []
    # Like last for cost, a subagent file's uuids join the shared set only once it reads whole.
    added: set = set()
    clock, acc = (timing.clock(main=False, added=added), TimeAcc()) if timing else (None, None)
    try:
        for d in load(sub, SUB_MARKERS + TIME_MARKERS if timing else SUB_MARKERS, skipped):
            msg = d.get("message") or {}
            if sub_cwd is None and isinstance(d.get("cwd"), str):
                sub_cwd = d["cwd"]
            if d.get("type") == "assistant" and isinstance(msg, dict):
                if msg.get("id") and isinstance(msg.get("usage"), dict):
                    last[msg["id"]] = (msg["usage"], call_model(msg))
                launched += [b["id"] for b in msg.get("content") or [] if isinstance(b, dict) and b.get("type") == "tool_use"
                             and b.get("name") in LAUNCH_TOOLS and isinstance(b.get("id"), str)]
            if clock is not None:
                t = _timed(d)
                if t is not None:
                    clock.tick(d, t, acc)
    except OSError as e:
        _skipped(sub, e, skipped)
        return
    if acc is not None:
        timing.uuids |= added
        tape.sub_time.append((tool_use_id, acc))
    if launched:
        tape.nested.append((tool_use_id, launched))
    if last:
        fresh = [um for mid, um in last.items() if mid not in seen]
        seen.update(last)
        raw: dict = {}
        cost = 0
        for u, model in fresh:
            counts = raw_counts(u)
            cost += weighted(counts)
            add_raw(raw, model, counts)
        tape.subs.append((tool_use_id, cost, bool(fresh), sub_cwd, raw))


def scan_session(path: Path, seen: set[str], timing: Timing | None = None, skipped: list | None = None, *,
                 defer: bool = False) -> Tape:
    """scan() one session file, then sum each of its subagent files (last usage per message id wins).

    Subagent files are every agent-*.jsonl[.gz] under <dir>/<session>/subagents/,
    workflow agents included (journal.jsonl never matches). seen is shared
    across every file collect() reads: an id counted anywhere else adds nothing.
    With timing, each subagent file also runs its own Clock (no operator events).
    With defer, no subagent file is read here: they wait in tape.pending for collect().
    """
    key = session_key(path)
    tape = scan(load(path, MARKERS + TIME_MARKERS if timing else MARKERS, skipped), seen, timing)
    tape.session = tape.session or key
    if defer:
        tape.pending = _sub_files(path, tape)
    else:
        for sub, tool_use_id, _ in _sub_files(path, tape):
            _read_sub(sub, tool_use_id, tape, seen, timing, skipped)
    return tape


def _nest(tape: Tape, launches: dict) -> None:
    """Add to launches the ids tape's subagents launched, each at its launcher's (pair, step), to any depth (#1053).

    An id already present is never replaced, so a main-transcript launch wins. A launcher that is itself in no
    launch yet is retried until a pass places none; its ids then stay absent, which charges them to START. Safe to
    repeat as more of the tape's subagent files are read.
    """
    todo = tape.nested
    while todo:
        left = []
        for tool_use_id, ids in todo:
            at = launches.get(tool_use_id)
            if at is None:
                left.append((tool_use_id, ids))
            else:
                for i in ids:
                    launches.setdefault(i, at)
        if len(left) == len(todo):
            return
        todo = left


def _read_pending(tapes: list, replays: list, keep: Callable[[tuple], bool], seen: set[str],
                  timing: Timing | None, skipped: list | None) -> set:
    """Read the deferred subagent files collect() keeps; return the launch ids of those left unread.

    A file is kept when its own session charges it to a kept pair or any session launched its id under
    one. Copies load together: files that share a launch id or a copy key form one group, read whole.

    Reading a file can place the agents it launched (_nest), so this repeats until a round adds no group; a group
    is tried once, whether or not its files open. A nested agent has its launcher's pair, so the launchers of a
    kept one are kept too and no other file is needed, except when START is kept: a launch id main lacks may be
    nested under a pair that is not, and only the session's other subagent files can tell, so all are read.
    """
    group: dict = {}

    def root(x):
        while group.setdefault(x, x) != x:
            x = group[x]
        return x

    for t, _ in tapes:
        for _, i, k in t.pending:
            a, b = root(("key", k)), root(("id", i) if i is not None else ("key", k))
            if a != b:
                group[a] = b
    paired = [(t, launches) for (t, _), (_, launches, _, _) in zip(tapes, replays)]
    whole = [keep(START[0]) and any(i is not None and i not in launches for _, i, _ in t.pending) for t, launches in paired]
    done: set = set()
    while True:
        for t, launches in paired:
            _nest(t, launches)
        load_ids = {i for _, launches in paired for i, (pair, _) in launches.items() if keep(pair)}
        roots = {root(("key", k)) for (t, launches), every in zip(paired, whole) for _, i, k in t.pending
                 if every or keep(launches.get(i, START)[0]) or i in load_ids} - done
        if not roots:
            break
        for t, _ in paired:
            for sub, i, k in t.pending:
                if root(("key", k)) in roots:
                    _read_sub(sub, i, t, seen, timing, skipped)
        done |= roots
    return {i for t, _ in paired for _, i, k in t.pending if i is not None and root(("key", k)) not in done}


def _split_project(name: str, args: tuple, known: set[str]) -> tuple:
    """args with each --project=X as the two words --project X; after a leading known project, or after a leading
    issue where name's grammar has no --project option, it is note text."""
    if args and (args[0] in known or name in BARE_ISSUE and name != "history" and ISSUE_WORD.search(args[0])):
        return args
    return tuple(w for a in args for w in (a.split("=", 1) if a.startswith("--project=") else (a,)))


def _bare_issue(name: str, args: tuple, known: set[str], current: str) -> str | None:
    """The issue a bare number N in the issue slot of name's grammar (BARE_ISSUE) names, or None with no such N:
    Issue-Fork-N before --fork, else current, the project's issue in force, when it ends in -N, else Issue-N.

    So a fork issue already in force (Issue-Fork-N) stays; --origin after N names Issue-N.
    """
    slot = BARE_ISSUE.get(name)
    if slot is None:
        return None
    if args and args[0] in known:
        slot = 1
    elif "--project" in args:
        j = args.index("--project")
        args, slot = args[:j] + args[j + 2:], 0
    if len(args) <= slot or not re.fullmatch(r"[0-9]+", args[slot]):
        return None
    n, flag = args[slot], args[slot + 1:slot + 2]
    if flag == ("--fork",):
        return f"Issue-Fork-{n}"
    if current.endswith(f"-{n}") and flag != ("--origin",):
        return current
    return f"Issue-{n}"


def _typed_names(name: str, args: tuple, known: set[str], pair: tuple = (None, "")):
    """(project, issue) a typed command's args name: the project after --project or first; the bare number in
    the command's issue slot (pair, the one in force, can say which issue that is), else the last issue token."""
    args = _split_project(name, args, known)
    project, used = None, None
    if "--project" in args:
        j = args.index("--project") + 1
        if j < len(args) and args[j] in known:
            project, used = args[j], j
    if project is None and args and args[0] in known:
        project, used = args[0], 0
    issue = _bare_issue(name, args, known, pair[1] if project in (None, pair[0]) else "")
    if issue is not None:
        return project, issue
    for j, a in enumerate(args):
        m = ISSUE_TOKEN.search(a) if j != used and a not in known else None   # a project never doubles as the issue
        if m:
            issue = m.group(1)
    return project, issue


def _typed_hint(name: str, args: tuple, known: set[str]) -> str | None:
    """The project a typed /devagent:<name> <args> hints: the first known project, when no issue is named.

    A hint only places overhead; it never changes the pair. pull never hints. A driver hints even when it
    names an issue: it does not move the pair, so nothing else would place the calls before its dispatch (#884).
    """
    project, issue = _typed_names(name, args, known)
    if name == "pull" or (issue is not None and name not in DRIVERS):
        return None
    return project or next((a for a in _split_project(name, args, known) if a in known), None)


def _assigned_projects(cmd: str) -> tuple[str, ...]:
    """The literal values a Bash command assigns to DEVAGENT_PROJECT, in order."""
    if "DEVAGENT_PROJECT=" not in cmd:   # the common case: skip the regex on every other Bash command
        return ()
    return tuple(next(g for g in m if g) for m in PROJECT_ASSIGN.findall(cmd))


PULL_FLAGS = ("--origin", "--fork")


def _pull_issue(args: tuple) -> str | None:
    """The issue a typed pull names, or None for any shape pull.sh rejects (#1099): Issue-Fork-N for the fork
    source, else Issue-N (#891; #613 allows no other dir_prefix).

    pull.sh's grammar: <project> <N> [--origin|--fork], the flag anywhere after the
    project; or the legacy <project> origin|fork <N>, which ignores anything after
    the number (it read only $1..$3) but not a source flag.
    tests/fixtures/pull-forms.tsv pins both readers to the same answers.
    """
    if not args or args[0].startswith("-"):
        return None
    tail = args[1:]
    if any(a.startswith(("--origin=", "--fork=")) for a in tail):
        return None
    flags = [a for a in tail if a in PULL_FLAGS]
    rest = [a for a in tail if a not in PULL_FLAGS]
    if len(flags) > 1:
        return None
    if rest and rest[0] in ("origin", "fork"):
        if flags:
            return None
        n = rest[1] if len(rest) > 1 else ""
    elif len(rest) == 1:
        n = rest[0]
    else:
        return None
    if not re.fullmatch(r"[0-9]+", n):
        return None
    return f"Issue-Fork-{n}" if flags == ["--fork"] or rest[0] == "fork" else f"Issue-{n}"


def _typed_pair(name: str, args: tuple, pair: tuple, step: str, known: set[str], pulled: str | None = None):
    """The (pair, step) after a typed /devagent:<name> <args>; pulled is the id a pull's result printed."""
    if name in DRIVERS:
        return pair, step
    if name == "pull":
        issue = _pull_issue(args)
        if issue is not None:
            return (args[0], pulled or issue), name
        return pair, step                          # a shape pull.sh rejects
    project, issue = _typed_names(name, args, known, pair)
    if issue is None:
        return pair, name
    if project is not None:
        return (project, issue), name
    # An issue with no project keeps the pair only when it is the same issue.
    return (pair if issue == pair[1] else (NO_PROJECT, issue)), name


def replay(tape: Tape, known: set[str]):
    """Run the pair state machine over a tape, and beside it the project hint (#732).

    Return ([(pair, step, Row, (hint, cwd))], {Agent tool_use id: (pair, step)},
    [(pair, step, TimeAcc)], {Agent tool_use id: (hint, cwd)}). The hint never moves the pair.
    Every step change closes the time bucket, so each bucket has one step (#1167).
    """
    pair, step = START
    hint = None
    buckets, launches, timed, places = [], {}, [], {}
    for e in tape.events:
        kind = e[0]
        if kind == "calls":
            buckets.append((pair, step, e[1], (hint, e[2])))
        elif kind == "time":
            timed.append((pair, step, e[1]))
        elif kind == "dispatch":
            pair, step = (e[1], e[2]), e[3]
        elif kind == "typed":
            pair, step = _typed_pair(e[1], e[2], pair, step, known, *e[3:])
            hint = _typed_hint(e[1], e[2], known) or hint
        elif kind == "skill":
            step = e[1]
        elif kind == "hint":
            hint = next((v for v in reversed(e[1]) if v in known), hint)
        elif kind == "launch":
            launches[e[1]] = (pair, step)
            places[e[1]] = (hint, e[2])
    return buckets, launches, timed, places


class Overhead:
    """One overhead line's figures: per-step Rows, sessions, sources, and calls per placement rule."""
    __slots__ = ("steps", "sessions", "sources", "rules")

    def __init__(self):
        self.steps: dict[str, Row] = {}
        self.sessions: set[str] = set()
        self.sources: set[tuple] = set()
        self.rules = {"hint": 0, "cwd": 0, "unassigned": 0}


def _charge_overhead(overhead: dict, place: tuple, step: str, session: str, origin: tuple):
    """The Overhead slot for place, with session and origin recorded, and its Row for step."""
    o = overhead.setdefault(place, Overhead())
    o.sessions.add(session)
    o.sources.add(origin)
    return o, o.steps.setdefault(step, Row())


def _place(hint: str | None, cwd: str | None, dirs: list[tuple[str, str]], cache: dict):
    """Where an overhead call goes, first rule that applies: the session hint, the cwd's project, else unassigned."""
    if hint is not None:
        return ("project", hint), "hint"
    project = _dir_project(cwd, dirs, cache) if cwd else None
    if project is not None:
        return ("project", project), "cwd"
    return ("unassigned", _norm(cwd) if cwd else "(no cwd)"), "unassigned"


def collect(dirs: list[Path], issue_filter: str | None, project_filter: str | None = None, *,
            hosts: dict | None = None, sources: dict | None = None,
            timing: TimeRules | None = None, times: dict | None = None,
            overhead: dict | None = None, skipped: list | None = None,
            written_since: float | None = None, unread: list | None = None,
            step_times: dict | None = None, printed: Callable[[tuple], bool] | None = None,
            spans: dict | None = None, own_host: str = "local"):
    """Return ({(project, issue): {step: Row}}, {(project, issue): {sessionId}}), each filter an exact match.

    Every session is scanned before any is replayed: a typed command names a
    known project if ANY scanned dispatch header names it, even in a later file.
    One set of message ids spans every file, so a call is counted once however
    many copies of its transcript are read. hosts maps a dir to its archive
    partition (absent: "local"); a dict passed as sources is filled
    {pair: {(host, cwd_slug, sessionId)}}. With timing, a dict passed as times
    is filled {pair: TimeAcc} under the same filters; one set of record uuids
    spans every file, as message ids do; a dict passed as step_times is filled
    {pair: {step: StepTime}} (#1167): main time by the step in force, subagent time
    by its launch's step, so each pair's steps sum to its busy time. A dict passed as spans is
    filled {pair: {host: (busy, waiting)}} (#1343) under the same filters: lists of (start, end),
    not joined (joined() does that), where busy is every interval in agent wall time and host is
    the partition, or own_host for a dir not in hosts. A dict passed as overhead is filled
    {("project", P) | ("unassigned", cwd): Overhead} with the (no project)/(no issue)
    calls, charged at the same sites and from the same Rows, so it sums to that pair.
    A list passed as skipped (#735) receives (path, message) for every file skipped
    or truncated, the message being the warning's text after "cost-report: ".
    With written_since (#1229, epoch seconds), a session whose file and every file under its
    subagents dir were last written before it is not read at all; a list passed as unread
    receives each such path. Those files are neither scanned, nor counted as skipped.

    printed is the set of pairs the caller prints, as a predicate (#1084). Subagent reads are
    deferred when a filter or printed is given and overhead is not: every session file is
    scanned and replayed first, then a subagent file is read only when its own session charges
    it to a kept pair (printed, else the filters), when any read session launched its id under
    a kept pair, a launch made by a subagent included (#1053), or when a copy of it is read for
    either reason (copies: files linked by a shared launch id or copy key, read as one group).
    _read_pending says when (no project)/(no issue) being kept widens that. A file
    not read is never opened, so it is never reported skipped or truncated; under timing its
    launch id still counts as having a subagent file (the presence rule), so a wait on it is
    not busy, in main or in a subagent. The rows, times and step_times returned, and when deferred the sources,
    cover only the kept pairs that are printed. With no filter, or with overhead, every
    subagent file is read as its session is scanned. The printed lines match an inline read
    under three conditions: no message id or record uuid is shared by two subagent files that are
    not copies of each other, none is shared by a subagent file and the main file of a
    session read after it, and no launch id is made by two subagent files charged to different
    pairs. Otherwise a file left unread, or read after the later main file, no
    longer claims the id first (each case is pinned as an accepted divergence in the tests).
    """
    hosts = hosts or {}
    sources = {} if sources is None else sources
    clocks = Timing(timing) if timing is not None else None
    found = [(p, d, _stat_mtime(p)) for d in dirs for p in _transcripts(d.glob("*.jsonl*"))]
    if written_since is not None:
        old = {p for p, _, m in found if _written_before(p, written_since, m)}
        if unread is not None:
            unread.extend(p for p, _, _ in found if p in old)
        found = [t for t in found if t[0] not in old]
    files = [(p, d) for p, d, _ in sorted(found, key=lambda t: (t[2] or 0.0, session_key(t[0]), str(t[0])))]

    def wanted(pair):
        return (not issue_filter or pair[1] == issue_filter) and (not project_filter or pair[0] == project_filter)

    defer = overhead is None and (printed is not None or bool(issue_filter) or bool(project_filter))
    keep = printed or wanted
    # One unreadable file is skipped with a warning, not allowed to sink a report over every dir.
    tapes, span_hosts = [], []
    seen: set[str] = set()
    for p, d in files:
        try:
            tapes.append((scan_session(p, seen, clocks, skipped, defer=defer), (hosts.get(d, "local"), d.name)))
            span_hosts.append(hosts.get(d, own_host))
        except OSError as e:
            _skipped(p, e, skipped)
    tables = _project_tables()
    known = set(tables).union(*(t.dispatched for t, _ in tapes))
    # Deferred reads need every replay first; otherwise each session replays in the charge loop, one held at a time.
    replays = [replay(t, known) for t, _ in tapes] if defer else (replay(t, known) for t, _ in tapes)
    present = _read_pending(tapes, replays, keep, seen, clocks, skipped) if defer else set()
    pdirs, cache = (project_dirs(tables), {}) if overhead is not None else ([], {})
    # A wait on a launched agent is not busy, in main or in a subagent, when a subagent file under its id was
    # read: that file's records carry the work, whichever pair they are charged to.
    # A file skipped as unprinted counts as present (the presence rule): it is never opened, even to fail.
    sub_ids = {i for t, _ in tapes for i, _ in t.sub_time if i is not None} | present
    rows: dict[tuple, dict[str, Row]] = defaultdict(dict)
    sessions: dict[tuple, set[str]] = defaultdict(set)
    acc: dict[tuple, TimeAcc] = defaultdict(TimeAcc)
    per_step: dict[tuple, dict[str, StepTime]] = defaultdict(dict)
    by_host: dict[tuple, dict[str, tuple[list, list]]] = defaultdict(dict)

    def charge(pair, step, a: TimeAcc, main: bool, host: str):
        acc[pair].merge(a)
        st = per_step[pair].setdefault(step, StepTime())
        st.merge(a)
        linked = [(start, end) for i, start, end in a.linked_waits if i not in sub_ids and end > start]
        for start, end in linked:
            acc[pair].add_busy(start, end, kind_slot("agents", main))
            st.add(start, end, kind_slot("agents", main))
        busy = a.spans + linked
        if busy or a.waits:
            both = by_host[pair].setdefault(host, ([], []))
            both[0].extend(busy)
            both[1].extend(a.waits)

    for (tape, where), (buckets, launches, timed, places), host in zip(tapes, replays, span_hosts):
        origin = (*where, tape.session)
        _nest(tape, launches)
        for pair, step, b, (hint, cwd) in buckets:
            if b.calls:
                rows[pair].setdefault(step, Row()).add(b.calls, b.peak, b.main, b.raw)
                if overhead is not None and pair == START[0]:
                    place, rule = _place(hint, cwd, pdirs, cache)
                    o, row = _charge_overhead(overhead, place, step, tape.session, origin)
                    row.add(b.calls, b.peak, b.main, b.raw)
                    o.rules[rule] += b.calls
            sessions[pair].add(tape.session)
            sources.setdefault(pair, set()).add(origin)
        for tool_use_id, cost, fresh, sub_cwd, sub_raw in tape.subs:
            pair, step = launches.get(tool_use_id, START)
            if fresh:
                rows[pair].setdefault(step, Row()).add_sub(cost, sub_raw)
                if overhead is not None and pair == START[0]:
                    hint, cwd = places.get(tool_use_id, (None, None))
                    place, _ = _place(hint, cwd or sub_cwd, pdirs, cache)
                    _charge_overhead(overhead, place, step, tape.session, origin)[1].add_sub(cost, sub_raw)
            sources.setdefault(pair, set()).add(origin)
        for pair, step, a in timed:
            charge(pair, step, a, True, host)
        for tool_use_id, a in tape.sub_time:
            charge(*launches.get(tool_use_id, START), a, False, host)

    def shown(pair):
        return wanted(pair) and (printed is None or printed(pair))

    if defer:
        for k in [k for k in sources if not keep(k)]:
            del sources[k]
    if times is not None:
        times.update((k, v) for k, v in acc.items() if shown(k))
    if step_times is not None:
        step_times.update((k, v) for k, v in per_step.items() if shown(k))
    if spans is not None:
        spans.update((k, v) for k, v in by_host.items() if shown(k))
    return {k: v for k, v in rows.items() if shown(k)}, sessions


def label(pair: tuple) -> str:
    return f"{pair[0]}/{pair[1]}"


def _m(x: float) -> str:
    return f"{x / 1e6:.2f}"


def _h(x: float) -> str:
    return f"{x / 3600:.2f}"


def _figures(steps: dict[str, Row]):
    """(calls, peak context, main, sub) over a pair's or an overhead line's steps."""
    return (sum(r.calls for r in steps.values()), max((r.peak for r in steps.values()), default=0),
            sum(r.main for r in steps.values()), sum(r.sub for r in steps.values()))


def summary_line(heading: str, steps: dict[str, Row], n_sessions: int) -> str:
    calls, peak, main, sub = _figures(steps)
    return (
        f"{heading}: {(main + sub) / 1e6:.1f}M input-token equivalents over "
        f"{n_sessions} session(s), {calls} calls, peak context {peak // 1000}K "
        f"(main {main / 1e6:.1f}M, subagents {sub / 1e6:.1f}M)"
    )


def time_line(pair: tuple, a: TimeAcc) -> str:
    return (
        f"{label(pair)} time: agent wall {_h(a.wall())}h, agent busy {_h(a.busy)}h, "
        f"operator {_h(a.operator)}h ({a.events} operator events, {a.returns} returns after absence, "
        f"{a.fallback} by fallback)"
    )


def _header(source: str) -> list[str]:
    return [
        f"Token cost by step, from {source}",
        "input-token equivalents, weighted by price vs base input: cache read 0.1, "
        "cache write 1.25 (5m) / 2 (1h), output 5",
    ]


def kind_line(pair: tuple, a) -> str:
    """The --summary --time line of a pair's busy hours per kind (#1167)."""
    k = a.kinds
    mm, ms = k[kind_slot("model", True)], k[kind_slot("model", False)]
    rest = ", ".join(f"{kind} {_h(kind_total(k, kind))}h" for kind in KINDS[1:])
    return f"{label(pair)} busy by kind: model {_h(mm + ms)}h (main {_h(mm)}h, subagents {_h(ms)}h), {rest}"


def report(rows, sessions, source: str, summary: bool, times: dict | None = None,
           rules: TimeRules | None = None, step_times: dict | None = None) -> str:
    """The text report; with rules (--time), the rule line heads it and each pair's time line follows its cost line.

    Under --time, --summary adds each pair's busy by kind line after its time line, and the full
    report adds the per-step time table (from step_times) under each cost table (#1167).
    """
    out = [] if summary else _header(source)
    if rules is not None:
        out.append(rules.rule_line())
    for pair, steps in rows.items():
        line = summary_line(label(pair), steps, len(sessions.get(pair, ())))
        a = (times or {}).get(pair) or TimeAcc()
        lines = [line] if rules is None else [line, time_line(pair, a)] + ([kind_line(pair, a)] if summary else [])
        if summary:
            out += lines
            continue
        out += ["", *lines, *_steps_block(steps)]
        if rules is not None and step_times is not None:
            out += _time_steps_block(steps, step_times.get(pair, {}))
    return "\n".join(out)


def _steps_block(steps: dict[str, Row]) -> list[str]:
    """The per-step table under a heading: the column header, then one row per step."""
    total = sum(r.main + r.sub for r in steps.values()) or 1.0
    out = [f"  {'step':<22}{'calls':>6}{'peak ctx':>10}{'main M':>9}{'sub M':>8}{'total M':>9}{'share':>7}"]
    for step, r in steps.items():
        out.append(
            f"  {step:<22}{r.calls:>6}{r.peak // 1000:>9}K{_m(r.main):>9}{_m(r.sub):>8}"
            f"{_m(r.main + r.sub):>9}{100 * (r.main + r.sub) / total:>6.0f}%"
        )
    return out


# The per-step time table's columns (#1167): hours, then tokens per busy hour.
TIME_COLUMNS = ("busy h", "main model h", "sub model h", "tests h", "ci h", "devagent h", "git h", "agents h",
                "other h", "M/busy h")
# Under this many busy seconds (0.05 h) a step's M/busy h prints as -.
MIN_BUSY_S = 180


def _step_order(steps: dict, st: dict) -> list[str]:
    """The cost table's steps, then the steps with time and no API call, in first-charged order."""
    return list(steps) + [s for s in st if s not in steps]


def _time_steps_block(steps: dict[str, Row], st: dict) -> list[str]:
    """The per-step time table: busy hours, model hours main and subagent, the other kinds' hours, M/busy h."""
    out = [f"  {'step':<22}" + "".join(f"{c:>{len(c) + 2}}" for c in TIME_COLUMNS)]
    for step in _step_order(steps, st):
        t, r = st.get(step) or StepTime(), steps.get(step)
        k = t.kinds
        values = [t.busy, k[kind_slot("model", True)], k[kind_slot("model", False)]] + [
            kind_total(k, kind) for kind in KINDS[1:]]
        cells = "".join(f"{v / 3600:>{len(c) + 2}.2f}" for c, v in zip(TIME_COLUMNS, values))
        tokens = r.main + r.sub if r else 0.0
        width = len(TIME_COLUMNS[-1]) + 2
        rate = f"{'-':>{width}}" if t.busy < MIN_BUSY_S else f"{tokens / 1e6 / (t.busy / 3600):>{width}.2f}"
        out.append(f"  {step:<22}{cells}{rate}")
    return out


def kinds_json(kinds: list) -> dict:
    """A kinds list as {"main": {kind: s}, "subagents": {kind: s}}: every kind, seconds rounded to 2 decimals."""
    return {who: {kind: round(kinds[kind_slot(kind, main)], 2) for kind in KINDS}
            for who, main in (("main", True), ("subagents", False))}


def raw_json(steps: dict[str, Row]) -> list[dict]:
    """A pair's or an overhead line's raw counts per model, summed over steps, sorted by model.

    A model whose five counts are all zero (a <synthetic> record) has no entry.
    """
    raw: dict = {}
    for r in steps.values():
        merge_raw(raw, r.raw)
    return [{"model": m, **dict(zip(RAW_CLASSES, c))} for m, c in sorted(raw.items()) if any(c)]


def _sources_json(sources) -> list[dict]:
    return [{"cwd_slug": c, "host": h, "session": s} for c, h, s in sorted((c, h, s) for h, c, s in sources)]


def _overhead_order(ov: dict):
    """Project lines by name, then unassigned lines by cwd."""
    return sorted(ov.items(), key=lambda kv: (kv[0][0] != "project", kv[0][1]))


def overhead_heading(key: tuple, o: Overhead) -> str:
    kind, name = key
    if kind == "project":
        return summary_line(f"{name}/(overhead)", o.steps, len(o.sessions)) + \
            f"; hint {o.rules['hint']}, cwd {o.rules['cwd']}"
    return summary_line(f"(unassigned) {name}", o.steps, len(o.sessions))


def report_overhead(ov: dict, source: str, summary: bool) -> str:
    """The --overhead text report, in report()'s shape: one line (or block) per project, then per unassigned cwd."""
    out = [] if summary else _header(source)
    for key, o in _overhead_order(ov):
        out += [overhead_heading(key, o)] if summary else ["", overhead_heading(key, o), *_steps_block(o.steps)]
    return "\n".join(out)


def overhead_objects(ov: dict) -> list[dict]:
    """One object per --overhead line, figures rounded to 2 decimals."""
    out = []
    for (kind, name), o in _overhead_order(ov):
        calls, peak, main, sub = _figures(o.steps)
        out.append({
            "calls": calls,
            "cwd": None if kind == "project" else name,
            "main": round(main, 2),
            "peak_context": peak,
            "project": name if kind == "project" else UNASSIGNED,
            "raw": raw_json(o.steps),
            "rules": dict(o.rules),
            "sessions": len(o.sessions),
            "sources": _sources_json(o.sources),
            "subagents": round(sub, 2),
            "total": round(main + sub, 2),
        })
    return out


def report_overhead_json(ov: dict) -> str:
    """One JSON object per --overhead line, keys sorted."""
    return "\n".join(json.dumps(o, sort_keys=True) for o in overhead_objects(ov))


def _steps_json(steps: dict[str, Row], st: dict) -> dict:
    """A pair's "steps" object (#1167): per step its calls, tokens, busy seconds and seconds per kind."""
    out = {}
    for step in _step_order(steps, st):
        t, r = st.get(step) or StepTime(), steps.get(step) or Row()
        out[step] = {"agent_busy_s": round(t.busy, 2), "busy_by_kind_s": kinds_json(t.kinds), "calls": r.calls,
                     "main": round(r.main, 2), "subagents": round(r.sub, 2), "total": round(r.main + r.sub, 2)}
    return out


def pair_objects(rows, sessions, sources, times: dict | None = None, rules: TimeRules | None = None,
                 step_times: dict | None = None) -> list[dict]:
    """One object per pair, in report() order, figures rounded to 2 decimals.

    With rules (--time), each object also carries the pair's time figures (seconds), its busy seconds
    per kind as busy_by_kind_s (#1167) and the rules as time_rule; with step_times as well, "steps".
    """
    out = []
    for pair, steps in rows.items():
        calls, peak, main, sub = _figures(steps)
        extra = {}
        if rules is not None:
            a = (times or {}).get(pair) or TimeAcc()
            extra = {
                "agent_busy_s": round(a.busy, 2),
                "agent_wall_s": round(a.wall(), 2),
                "busy_by_kind_s": kinds_json(a.kinds),
                "fallback_events": a.fallback,
                "operator_events": a.events,
                "operator_s": round(a.operator, 2),
                "returns_after_absence": a.returns,
                "time_rule": rules.as_json(),
            }
            if step_times is not None:
                extra["steps"] = _steps_json(steps, step_times.get(pair, {}))
        out.append({
            **extra,
            "calls": calls,
            "issue": pair[1],
            "main": round(main, 2),
            "peak_context": peak,
            "project": pair[0],
            "raw": raw_json(steps),
            "sessions": len(sessions.get(pair, ())),
            "sources": _sources_json(sources.get(pair, ())),
            "subagents": round(sub, 2),
            "total": round(main + sub, 2),
        })
    return out


def report_json(rows, sessions, sources, times: dict | None = None, rules: TimeRules | None = None,
                step_times: dict | None = None) -> str:
    """One JSON object per pair (pair_objects), keys sorted."""
    return "\n".join(json.dumps(o, sort_keys=True)
                     for o in pair_objects(rows, sessions, sources, times, rules, step_times))


def archive_dirs(archive: Path) -> list[Path]:
    """Every <archive>/<host>/<cwd-slug> dir, sorted by host then slug (manifest.jsonl, last-run skipped)."""
    return [c for h in sorted((p for p in archive.iterdir() if p.is_dir()), key=lambda p: p.name)
            for c in sorted((p for p in h.iterdir() if p.is_dir()), key=lambda p: p.name)]


def transcripts_root() -> Path:
    """Where Claude Code keeps one transcript dir per working directory."""
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude") / "projects"


def default_dirs() -> list[Path]:
    """The current directory's transcript dirs (the slug matched case-insensitively)."""
    slug = re.sub(r"[^A-Za-z0-9]", "-", os.getcwd()).lower()
    return [p for p in all_dirs() if p.name.lower() == slug]


def all_dirs() -> list[Path]:
    """Every transcript dir on this machine, sorted by name."""
    return sorted((p for p in transcripts_root().glob("*") if p.is_dir()), key=lambda p: p.name)


def _nonempty(value: str) -> str:
    if not value:
        raise argparse.ArgumentTypeError("must not be empty")
    return value


def _minutes(value: str) -> float:
    try:
        x = float(value)
    except ValueError:
        raise argparse.ArgumentTypeError(f"not a number of minutes: {value!r}") from None
    if not math.isfinite(x) or x <= 0:
        raise argparse.ArgumentTypeError(f"must be a finite number of minutes > 0: {value!r}")
    return x


# --since anchor (#1229). milestones.py's _AT_RE grammar, matched whole after stripping surrounding
# whitespace (a CRLF-pulled `- Created:` value). It departs from _AT_RE on purpose: offset hours past 23
# or minutes past 59 are refused, where milestones' timedelta arithmetic accepts them.
SINCE_RE = re.compile(r"([0-9]{4})-([0-9]{2})-([0-9]{2})(?:T([0-9]{2}):([0-9]{2})(?::([0-9]{2}))?)?"
                      r"(Z|([+-])([01][0-9]|2[0-3]):([0-5][0-9]))?")
# The margin is fixed here, not by the caller, so a test pins it (#1229).
SINCE_MARGIN_S = 86400


def since_epoch(value: str) -> float:
    """A --since anchor as epoch seconds: a date alone is 00:00Z, a time with no offset is UTC,
    `Z` is UTC and `±HH:MM` is subtracted. ValueError on anything else or an impossible date."""
    m = SINCE_RE.fullmatch(value.strip())
    if not m:
        raise ValueError(f"bad anchor {value!r}")
    y, mo, d, hh, mm, ss, _, sign, oh, om = m.groups()
    base = datetime(int(y), int(mo), int(d), int(hh or 0), int(mm or 0), int(ss or 0),
                    tzinfo=timezone.utc).timestamp()
    if sign:
        # Applied to the epoch float: datetime arithmetic overflows at the year bounds.
        base -= (1 if sign == "+" else -1) * (int(oh) * 3600 + int(om) * 60)
    return base


def _since(value: str) -> tuple[str, float]:
    try:
        return value.strip(), since_epoch(value)
    except (ValueError, OverflowError):
        raise argparse.ArgumentTypeError(
            f"not a date or ISO time: {value!r} (YYYY-MM-DD, or YYYY-MM-DDTHH:MM[:SS] then optionally "
            "Z or ±HH:MM; no offset is UTC)") from None


# --time parameters: flag, TimeRules attribute (the defaults live in TimeRules).
TIME_FLAGS = (("--idle-gap", "idle_gap"), ("--tool-gap", "tool_gap"), ("--attention-cap", "attention_cap"))


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--transcripts", action="append", type=Path,
                    help="a Claude Code project transcript dir (repeatable); overrides --project, --all-dirs "
                         "and --overhead; "
                         "default: the current directory's")
    ap.add_argument("--project", type=_nonempty,
                    help="report only this project (exact match); reads every transcript dir")
    ap.add_argument("--issue", help="report only this issue (Issue-N, Issue-Fork-N, or N, which means Issue-N)")
    ap.add_argument("--all-dirs", action="store_true",
                    help="read every transcript dir under <CLAUDE_CONFIG_DIR or ~/.claude>/projects")
    ap.add_argument("--archive", type=Path,
                    help="read a scripts/archive-transcripts.sh archive (every host and cwd partition, "
                         ".jsonl.gz); alone it reads no live dir, --all-dirs/--project/--overhead/--transcripts add them")
    out = ap.add_mutually_exclusive_group()
    out.add_argument("--summary", action="store_true", help="one line per (project, issue) pair")
    out.add_argument("--json", action="store_true",
                     help="one JSON object per (project, issue) pair, with the transcript files it came from")
    ap.add_argument("--time", action="store_true", help="add agent and operator time per pair")
    ap.add_argument("--overhead", action="store_true",
                    help="report (no project)/(no issue) cost as per-project overhead: hint, then cwd, "
                         "else (unassigned); reads every transcript dir")
    ap.add_argument("--since", type=_since, metavar="DATE_OR_TIME",
                    help="read only sessions last written on or after this anchor minus one day "
                         "(YYYY-MM-DD or an ISO time; no offset is UTC); needs --issue")
    defaults = TimeRules()
    for flag, attr in TIME_FLAGS:
        ap.add_argument(flag, type=_minutes, metavar="MIN",
                        help=f"a --time rule parameter, in minutes; default {getattr(defaults, attr) / 60:g}")
    a = ap.parse_args(argv)
    unread: list[Path] = []
    cutoff = a.since[1] - SINCE_MARGIN_S if a.since else None

    def since_line():
        if a.since:
            print(f"cost-report: since {a.since[0]}: {len(unread)} session(s) not read", file=sys.stderr)
    given = {attr: 60 * getattr(a, attr) for _, attr in TIME_FLAGS if getattr(a, attr) is not None}
    if given and not a.time:
        ap.error(f"{next(f for f, attr in TIME_FLAGS if attr in given)} needs --time")
    if a.overhead and a.issue:
        ap.error("--overhead does not take --issue")
    if a.overhead and a.time:
        ap.error("--overhead does not take --time")
    if a.since and a.overhead:
        ap.error("--overhead does not take --since")
    if a.since and not a.issue:
        ap.error("--since needs --issue")
    rules = TimeRules(**given) if a.time else None
    times: dict = {}
    step_times: dict | None = {} if a.time else None
    issue = f"Issue-{a.issue}" if a.issue and a.issue.isdigit() else a.issue
    every = (a.project or a.all_dirs or a.overhead) and not a.transcripts
    adirs: list[Path] = []
    if a.archive is not None:
        if not a.archive.is_dir():
            print(f"cost-report: no archive dir {a.archive}", file=sys.stderr)
            return 2
        adirs = archive_dirs(a.archive)
    # --archive alone reads no live dir; otherwise the current directory's is the default.
    live = a.transcripts or (all_dirs() if every else [] if a.archive is not None else default_dirs())
    if not (live or adirs) or not all(d.is_dir() for d in live):
        under = f"no transcript dir under {transcripts_root()}" + (f" or archive {a.archive}" if a.archive else "")
        print(f"cost-report: {under}" if every or (a.archive and not a.transcripts)
              else "cost-report: no transcript dir; pass --transcripts ~/.claude/projects/<slug>", file=sys.stderr)
        return 2
    dirs = live + adirs
    hosts = {d: d.parent.name for d in adirs}
    parts = []
    if live:
        parts.append(f"every transcript dir under {transcripts_root()} ({len(live)} dirs)" if every
                     else ", ".join(map(str, live)))
    if a.archive is not None:
        parts.append(f"archive {a.archive} ({len(adirs)} dirs)")
    source = "; ".join(parts)
    sources: dict = {}
    if a.overhead:
        ov: dict = {}
        collect(dirs, None, hosts=hosts, sources=sources, overhead=ov)
        if a.project:
            ov = {k: v for k, v in ov.items() if k == ("project", a.project)}
        if not ov:
            print("cost-report: no overhead calls" + (f" placed on project {a.project}" if a.project else ""),
                  file=sys.stderr)
            return 1
        if a.json:
            print(report_overhead_json(ov))
            return 0
        if hasattr(sys.stdout, "reconfigure"):   # an (unassigned) cwd may not fit the locale codec
            sys.stdout.reconfigure(encoding="utf-8")
        print(report_overhead(ov, source, a.summary))
        return 0
    if a.project and issue:
        # P/N first, then the (no project)/N calls that may be P's too.
        target, side = (a.project, issue), (NO_PROJECT, issue)
        rows, sessions = collect(dirs, issue, hosts=hosts, sources=sources, timing=rules, times=times,
                                 written_since=cutoff, unread=unread, step_times=step_times,
                                 printed=lambda pair: pair in (target, side))
        since_line()
        if target not in rows:
            print(f"cost-report: no calls attributed to {label(target)}", file=sys.stderr)
            if side in rows:
                hint = summary_line(label(side), rows[side], len(sessions.get(side, ())))
                print(f"cost-report: hint: {hint}", file=sys.stderr)
            return 1
        rows = {k: rows[k] for k in (target, side) if k in rows}
    else:
        rows, sessions = collect(dirs, issue, a.project, hosts=hosts, sources=sources, timing=rules, times=times,
                                 written_since=cutoff, unread=unread, step_times=step_times)
        since_line()
        if not rows:
            what = f"project {a.project}" if a.project else issue or "any issue"
            print(f"cost-report: no calls attributed to {what}", file=sys.stderr)
            return 1
    print(report_json(rows, sessions, sources, times, rules, step_times) if a.json
          else report(rows, sessions, source, a.summary, times, rules, step_times))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
