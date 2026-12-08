#!/usr/bin/env python3
"""`watchdog.sh fire`'s reason cleaner and transcript scan (#972). Called only by
scripts/watchdog.sh.

    python3 -X utf8 _watchdog_fire.py <transcript> [--reason-file <path>]

The raw reason comes on stdin, read only when there is no --reason-file. Paths
arrive in native form (`cygpath -m`). Stdout is binary, LF only, one item per
line; every field is cleaned so it stays one line:

    reason <cleaned reason>                always first, before the transcript is opened;
                                           (reason file blank) when a reason file cleans to nothing
    waiting transcript <tool>              0 or 1
    waiting subagent:<stem> <tool>         0 or 1
    note transcript missing <path> | note transcript unreadable | note subagents unreadable
    problem reason file unreadable | problem transcript scan failed (<ExceptionName>)

Exit 0, whatever the transcript holds; 2 usage.

A tool_use is pending when it is in the last run of consecutive `assistant`
records and no later `tool_result` carries its id; the last pending one is
named. Only `assistant` and `user` records shaped as a dict with a `type`
string, a dict `message` and a `content` list of dicts count, and a `user`
record whose `content` is a string (a typed prompt), which ends a run; in the parent
transcript a record whose `isSidechain` is true is skipped. The same rule,
without that filter, is applied to the newest `*.jsonl` (by mtime) at any depth
under `<transcript minus .jsonl>/subagents/`.

Python 3.8 syntax floor (W:d-961).
"""
from __future__ import annotations

import json
import os
import re
import sys
import unicodedata

REASON_MAX_CODEPOINTS = 300
REASON_FILE_MAX_BYTES = 64 * 1024
TAIL_BYTES = 8 * 1024 * 1024
TOOL_RE = re.compile(r"[A-Za-z0-9_.:-]{1,64}")
STEM_RE = re.compile(r"[A-Za-z0-9_.-]{1,80}")
USAGE = "_watchdog_fire.py <transcript> [--reason-file <path>]"


def clean(text: str) -> str:
    """The control-character rule: every Cc character becomes a space."""
    return "".join(" " if unicodedata.category(c) == "Cc" else c for c in text)


def clean_reason(raw: bytes) -> str:
    text = raw.decode("utf-8", errors="replace").rstrip("\r\n")
    return clean(text).rstrip(" ")[:REASON_MAX_CODEPOINTS]


def field(value: object, pattern: "re.Pattern[str]", fallback: str) -> str:
    if isinstance(value, str) and pattern.fullmatch(value):
        return value
    return fallback


def emit(line: str) -> None:
    sys.stdout.buffer.write(line.encode("utf-8", errors="replace") + b"\n")
    sys.stdout.buffer.flush()


def read_tail(path: str) -> list:
    """The last TAIL_BYTES of <path> as raw lines, a partial first line dropped."""
    with open(path, "rb") as f:
        f.seek(0, os.SEEK_END)
        size = f.tell()
        start = max(0, size - TAIL_BYTES)
        f.seek(start)
        data = f.read()
    lines = data.split(b"\n")
    if start > 0 and lines:
        lines = lines[1:]
    return lines


def records(lines: list, parent: bool) -> list:
    """The message records, in order, each as (type, content-list)."""
    out = []
    for raw in lines:
        raw = raw.rstrip(b"\r")
        if not raw.strip():
            continue
        try:
            rec = json.loads(raw.decode("utf-8", errors="replace"))
        except (ValueError, RecursionError):
            continue
        if not isinstance(rec, dict):
            continue
        rtype = rec.get("type")
        if rtype not in ("assistant", "user"):
            continue
        msg = rec.get("message")
        if not isinstance(msg, dict):
            continue
        content = msg.get("content")
        if rtype == "user" and isinstance(content, str):
            # A typed prompt: no tool_result, but it ends the assistant run before it,
            # so a tool_use an earlier turn abandoned is not named as pending.
            content = []
        elif not isinstance(content, list) or not all(isinstance(b, dict) for b in content):
            continue
        if parent and rec.get("isSidechain") is True:
            continue
        out.append((rtype, content))
    return out


def pending_tool(recs: list):
    """The name of the last pending tool_use in the last assistant run, or None."""
    # The last run of consecutive assistant records ends at the last assistant
    # record; the user records after it hold the later tool_results.
    last_asst = -1
    for i, (rtype, _) in enumerate(recs):
        if rtype == "assistant":
            last_asst = i
    if last_asst < 0:
        return None
    start = last_asst
    while start - 1 >= 0 and recs[start - 1][0] == "assistant":
        start -= 1
    answered = set()
    for rtype, content in recs[last_asst + 1:]:
        if rtype != "user":
            continue
        for block in content:
            if block.get("type") == "tool_result":
                answered.add(block.get("tool_use_id"))
    name = None
    found = False
    for rtype, content in recs[start:last_asst + 1]:
        for block in content:
            if block.get("type") != "tool_use":
                continue
            tid = block.get("id")
            if isinstance(tid, str) and tid in answered:
                continue
            name = block.get("name")
            found = True
    return field(name, TOOL_RE, "<unnamed tool>") if found else None


def scan(path: str, parent: bool):
    return pending_tool(records(read_tail(path), parent))


def newest_subagent(sub: str, notes: list):
    """The newest *.jsonl under <sub>, at any depth, or None."""
    errors = []
    best = None
    best_mtime = None
    for root, _dirs, files in os.walk(sub, onerror=errors.append):
        for name in files:
            if not name.endswith(".jsonl"):
                continue
            full = os.path.join(root, name)
            try:
                mtime = os.stat(full).st_mtime
            except OSError:
                continue
            if best_mtime is None or mtime > best_mtime:
                best, best_mtime = full, mtime
    if errors:
        notes.append("note subagents unreadable")
    return best


def main(argv: list) -> int:
    args = argv[1:]
    reason_file = None
    if len(args) == 3 and args[1] == "--reason-file" and args[2]:
        reason_file = args[2]
        args = args[:1]
    if len(args) != 1 or not args[0] or args[0].startswith("--"):
        sys.stderr.write("_watchdog_fire.py: usage: " + USAGE + "\n")
        return 2
    transcript = args[0]
    problems = []

    if reason_file is None:
        raw = sys.stdin.buffer.read()
        emit("reason " + clean_reason(raw))
    else:
        try:
            with open(reason_file, "rb") as f:
                raw = f.read(REASON_FILE_MAX_BYTES)
            # A file has no usage check: a blank one gets a placeholder, never `reason `.
            cleaned = clean_reason(raw)
            emit("reason " + (cleaned if cleaned.strip() else "(reason file blank)"))
        except OSError:
            emit("reason (reason file unreadable)")
            problems.append("problem reason file unreadable")

    notes = []
    try:
        tool = None
        if not os.path.lexists(transcript):
            notes.append("note transcript missing " + clean(transcript))
        else:
            try:
                tool = scan(transcript, parent=True)
            except OSError:
                notes.append("note transcript unreadable")
        if tool is not None:
            emit("waiting transcript " + tool)

        stem_path = transcript[:-len(".jsonl")] if transcript.endswith(".jsonl") else transcript
        sub = os.path.join(stem_path, "subagents")
        if os.path.isdir(sub):
            newest = newest_subagent(sub, notes)
            if newest is not None:
                try:
                    sub_tool = scan(newest, parent=False)
                except OSError:
                    sub_tool = None
                    notes.append("note subagents unreadable")
                if sub_tool is not None:
                    base = os.path.basename(newest)[:-len(".jsonl")]
                    emit("waiting subagent:" + field(base, STEM_RE, "<unnamed>") + " " + sub_tool)
    except Exception as exc:  # noqa: BLE001 - any scan failure is reported, never fatal
        problems.append("problem transcript scan failed (" + type(exc).__name__ + ")")

    for line in notes:
        emit(line)
    for line in problems:
        emit(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
