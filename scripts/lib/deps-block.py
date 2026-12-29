#!/usr/bin/env python3
"""Read the "## Dependencies" block of a capture's draft.md (#1105).

    ## Dependencies
    Blocked by: #12, owner/repo#34,
      https://github.com/o/r/issues/5
    Not blocking: #7 (shares the parser, either order works)

- "Blocked by:" is required: "none", or references split by commas.
- "Not blocking:" is optional: "<reference> (<reason>)" entries.
- Keys and "none" are read in any case, keys at the start of a line. An indented
  line continues the value above it; blank lines and whole-line comments are
  skipped; the block ends at the next heading.
- A reference is #N, owner/repo#N, an issue URL, a Jira key, disk:<N> or
  capture:<slug>. The forms are wbs-import.py's, not spelled again here.

Which heading is live follows flags_get (flags.sh), held together by
tests/deps-block.bats: nothing below "## Comments (" counts, nor in an HTML
comment or a backtick fence. A heading that a fence or comment hides without
ever closing is refused, not read as "no block". Known limit, as in flags.sh: a
tilde fence is not seen.

CLI: deps-block.py check <draft> [--repo <r>] [--backend <b>] [--slug <s>]
  stdout  one row per entry, in draft order:
          <blocked|not> TAB <form> TAB <reference as written> TAB <line>
          (form none, reference "-", for "Blocked by: none"); <line> is the key's.
  exit 0  read · 2 usage or an unreadable draft · 4 no live block, nothing printed
       3  refused: "deps-block: line <n>: <text>" on stderr. The text never repeats
          the draft: file.sh prints it before the leak gate has read the draft.
  Never 1, which is a Python crash. Both streams are UTF-8 with LF.
"""
from __future__ import annotations

import argparse
import importlib.util
import re
import sys
from pathlib import Path
from typing import NamedTuple

BLOCKED, NOT = "Blocked by:", "Not blocking:"
KEYS = {"blocked by": BLOCKED, "not blocking": NOT}
ROW = {BLOCKED: "blocked", NOT: "not"}
PLACEHOLDER = "<none, or a list"   # how the templates' value starts

BLANK = " \t\v\f\r"
HEADING_RE = re.compile(r"## Dependencies[ \t\v\f\r]*")
ANY_HEADING_RE = re.compile(r"#{1,6}(?:[ \t]|$)")
FENCE_RE = re.compile(r"[ \t\v\f\r]*```")
KEY_RE = re.compile(r"(blocked by|not blocking):(.*)", re.IGNORECASE | re.ASCII)
KEYLIKE_RE = re.compile(r"[A-Za-z][A-Za-z ]*:")
BULLET_RE = re.compile(r"[-*+][ \t]")
ENTRY_RE = re.compile(r"([^\s(]*)\s*(.*)", re.DOTALL)
CAPTURE_RE = re.compile(r"capture:[a-z0-9-]+")
REPO_RE = re.compile(r"[A-Za-z0-9._~/-]+")
NUMBER_RE = re.compile(r"[1-9][0-9]{0,9}")
GITHUB_COM_RE = re.compile(r"https?://github\.com/", re.IGNORECASE)
FORMS = "(#N, owner/repo#N, an issue URL, a Jira key or disk:<N>)"   # capture: is not offered until #1391


class Refusal(Exception):
    def __init__(self, line: int, text: str):
        super().__init__(text)
        self.line, self.text = line, text


class Entry(NamedTuple):
    key: str        # BLOCKED or NOT
    form: str       # num, ref, url, key, disk, capture; or none
    ref: str        # as written
    reason: str     # NOT entries only
    line: int       # the key's line
    identity: tuple  # equal for two spellings of one issue


class Value(NamedTuple):
    key: str
    line: int
    parts: list     # the value's text, one string per line


_forms = None


def _wbs_import():
    """wbs-import.py, the one home of the reference forms."""
    global _forms
    if _forms is None:
        path = Path(__file__).resolve().parent / "wbs-import.py"
        spec = importlib.util.spec_from_file_location("wbs_import", path)
        _forms = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(_forms)
    return _forms


# --- the block ---------------------------------------------------------------------

def _stray(line: int, text: str) -> Refusal:
    if BULLET_RE.match(text):
        return Refusal(line, "a bullet list is not read; put the entries on the Blocked by: line, separated by commas")
    if KEYLIKE_RE.match(text):
        return Refusal(line, "an unknown key; only Blocked by: and Not blocking: are read, each at the start of a line")
    return Refusal(line, "text that belongs to no key; start a line with Blocked by: or Not blocking:, "
                         "without markup, or indent it to continue the line above")


def _scan(text: str) -> tuple[int, dict[str, Value]] | None:
    """The heading's line and the live block's values by key, or None without one."""
    heading = 0          # line of the live heading
    inblock = comment = fence = False
    hidden_c = hidden_f = 0   # a heading inside the open comment, the open fence
    comment_at = fence_at = 0   # the line that opened each
    values: dict[str, Value] = {}
    last = None
    for n, raw in enumerate(text.split("\n"), start=1):
        line = raw.rstrip("\r")
        if line.startswith("## Comments ("):
            break
        # The order of these rules is flags_get's.
        opens = not comment and "<!--" in line
        if opens:
            comment_at = n
        if comment or opens:
            if inblock:
                before = line.partition("<!--")[0] if opens else ""
                after = line.rpartition("-->")[2] if "-->" in line else ""
                if before.strip(BLANK) or after.strip(BLANK):
                    raise Refusal(n, "a comment on a line with other text is not read; put it on its own line")
            if HEADING_RE.fullmatch(line):
                hidden_c = hidden_c or n
            comment = "-->" not in line
            if not comment:
                hidden_c = 0
            continue
        if FENCE_RE.match(line):
            if inblock:
                raise _stray(n, line.strip(BLANK))
            fence, hidden_f, fence_at = not fence, 0, n
            continue
        if fence:
            if HEADING_RE.fullmatch(line):
                hidden_f = hidden_f or n
            continue
        if HEADING_RE.fullmatch(line):
            if heading:
                raise Refusal(n, f"a second ## Dependencies heading; the first is on line {heading}")
            heading, inblock = n, True
            continue
        if ANY_HEADING_RE.match(line):
            inblock = False
        if not inblock or not line.strip(BLANK):
            continue
        body = line.strip(BLANK)
        key = KEY_RE.fullmatch(line)
        if key:
            name = KEYS[key.group(1).lower()]
            if name in values:
                raise Refusal(n, f"a second {name} line; the first is on line {values[name].line}")
            last = values[name] = Value(name, n, [key.group(2)])
        elif line[0] in " \t" and last and not BULLET_RE.match(body):
            last.parts.append(body)
        else:
            raise _stray(n, body)
    inside = "the ## Dependencies heading is inside a"
    if not heading and hidden_c:
        raise Refusal(hidden_c, f"{inside} comment that line {comment_at} opens and nothing closes; "
                                f"close it above the heading, or on line {comment_at} when it is only text")
    if not heading and hidden_f:
        raise Refusal(hidden_f, f"{inside} code fence that line {fence_at} opens and nothing closes; close it above the heading")
    return (heading, values) if heading else None


# --- the values --------------------------------------------------------------------

def _split(value: Value) -> list[str]:
    """The value's entries: split on the commas outside parentheses."""
    out, start, depth = [], 0, 0
    text = " ".join(value.parts)
    for i, ch in enumerate(text):
        if ch == "(":
            depth += 1
        elif ch == ")" and depth:
            depth -= 1
        elif ch == "," and not depth:
            out.append(text[start:i].strip())
            start = i + 1
    if depth:
        raise Refusal(value.line, f"{value.key} has an unclosed parenthesis")
    return out + [text[start:].strip()]


def _reference(ref: str, backend: str, repo: str) -> tuple[str, tuple] | None:
    """The reference's form and identity, or None when it is no reference."""
    imp = _wbs_import()
    if not ref.isascii() or not ref.isprintable():
        return None
    if CAPTURE_RE.fullmatch(ref):
        return ("capture", ("capture", ref))
    home = repo.casefold()
    m = imp.NUM_RE.fullmatch(ref)
    if m:
        form, number = "num", m.group(1)
        identity = ("disk", number) if backend == "disk" else ("repo", home, number)
    elif imp.URL_RE.fullmatch(ref) or ref.startswith(imp.DISK):
        parsed = imp.parse_ref(ref)
        if parsed is None:
            return None
        where, number = parsed
        form = "disk" if where == imp.DISK else "url"
        identity = (form, number if form == "disk" else ref)
        if form == "url" and backend == "github" and where and GITHUB_COM_RE.match(ref):
            identity = ("repo", where.casefold(), number)
    elif imp.JIRA_KEY_RE.fullmatch(ref):
        form, number, identity = "key", ref, ("key", ref)
    else:
        m = imp.REPO_NUM_RE.fullmatch(ref)
        if not m or not REPO_RE.fullmatch(m.group("repo")):
            return None
        form, number = "ref", m.group("n")
        identity = ("repo", m.group("repo").casefold(), number)
    if not NUMBER_RE.fullmatch(number.rpartition("-")[2]):
        return None
    return (form, identity)


def _reason(rest: str) -> tuple[str, str]:
    """(reason, text after it) of "(...) ...", whose parentheses balance."""
    depth = 0
    for i, ch in enumerate(rest):
        depth += (ch == "(") - (ch == ")")
        if not depth:
            return (rest[1:i].strip(), rest[i + 1:].strip())
    return (rest, "")   # not reached: _split refused an unclosed one


def _entries(value: Value, backend: str, repo: str, slug: str) -> list[Entry]:
    key, line = value.key, value.line
    text = " ".join(value.parts).strip()
    if text.startswith(PLACEHOLDER):
        raise Refusal(line, f"{key} still holds the template's placeholder; write none or a list of references")
    if not text:
        raise Refusal(line, f"{key} is empty; " + (
            "write none when nothing blocks this issue" if key == BLOCKED else "leave the line out"))
    parts = _split(value)
    if any(p.lower() == "none" for p in parts):
        if key == NOT:
            raise Refusal(line, f"{key} does not take none; leave the line out")
        if len(parts) > 1:
            raise Refusal(line, f"{key} none cannot be combined with entries")
        return [Entry(key, "none", "-", "", line, ("none",))]
    out: list[Entry] = []
    seen: dict[tuple, int] = {}
    for k, part in enumerate(parts, start=1):
        at = f"{key} entry {k}"
        if not part:
            raise Refusal(line, f"{at} is empty")
        ref, rest = ENTRY_RE.fullmatch(part).groups()
        found = _reference(ref, backend, repo)
        if found is None:
            hint = "; when nothing blocks this issue, write none" if key == BLOCKED and len(parts) == 1 else ""
            raise Refusal(line, f"{at} is not a reference {FORMS}{hint}")
        reason, after = _reason(rest) if rest.startswith("(") else ("", rest)
        if after:
            raise Refusal(line, f"{at} has text after its reference; separate references with commas")
        if key == NOT and not reason:
            raise Refusal(line, f"{at} needs a reason in parentheses")
        if key == BLOCKED and rest:
            raise Refusal(line, f"{at} takes no reason")
        form, identity = found
        if slug and ref == f"capture:{slug}":
            raise Refusal(line, f"{at} is this capture itself")
        if identity in seen:
            raise Refusal(line, f"{at} repeats entry {seen[identity]}")
        seen[identity] = k
        out.append(Entry(key, form, ref, reason, line, identity))
    return out


def parse(text: str, backend: str = "", repo: str = "", slug: str = "") -> list[Entry] | None:
    """The block's entries in draft order; None without a live block. Raises Refusal.

    backend and repo are the filing target's: they say which spellings name one
    issue. slug is the capture's own, which it may not name."""
    found = _scan(text)
    if found is None:
        return None
    heading, values = found
    if BLOCKED not in values:
        raise Refusal(heading, "the ## Dependencies block has no Blocked by: line")
    by_key = {key: _entries(v, backend, repo, slug) for key, v in values.items()}
    blockers = {entry.identity: j for j, entry in enumerate(by_key[BLOCKED], start=1)}
    for k, entry in enumerate(by_key.get(NOT, []), start=1):
        if entry.identity in blockers:
            raise Refusal(entry.line, f"{NOT} entry {k} is also entry {blockers[entry.identity]} of {BLOCKED}")
    return [e for entries in by_key.values() for e in entries]


# --- the command line ----------------------------------------------------------------

def _put(stream, text: str) -> None:
    stream.buffer.write(text.encode("utf-8", "surrogateescape"))
    stream.flush()


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="deps-block.py", allow_abbrev=False)
    ap.add_argument("verb", choices=["check"])
    ap.add_argument("draft")
    for flag in ("--repo", "--backend", "--slug"):
        ap.add_argument(flag, default="")
    args = ap.parse_args(argv)
    try:
        text = Path(args.draft).read_bytes().decode("utf-8", "surrogateescape")
    except (OSError, ValueError):
        _put(sys.stderr, "deps-block: cannot read the draft\n")
        return 2
    try:
        entries = parse(text, args.backend, args.repo, args.slug)
    except Refusal as why:
        _put(sys.stderr, f"deps-block: line {why.line}: {why.text}\n")
        return 3
    if entries is None:
        return 4
    _put(sys.stdout, "".join(f"{ROW[e.key]}\t{e.form}\t{e.ref}\t{e.line}\n" for e in entries))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
