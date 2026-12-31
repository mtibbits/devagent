#!/usr/bin/env python3
"""Read the "## Dependencies" block of a capture's draft.md (#1105), render the
body that is filed from it, and keep the state of its links (#1390).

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
          <blocked|not> TAB <form> TAB <reference as written> TAB <line> TAB <same 0|1> TAB <number|->
          (form none, reference "-", for "Blocked by: none"); <line> is the key's.
          same is 1 for an issue of the filing target itself, <number> its number.
  exit 0  read · 2 usage or an unreadable draft · 4 no live block, nothing printed
       3  refused: "deps-block: line <n>: <text>" on stderr. The text never repeats
          the draft: file.sh prints it before the leak gate has read the draft.

     deps-block.py render <draft> [the same flags] [--links]
  stdout  the body to file. "Blocked by:" becomes "Blocked by (not linked):" with the
          entries that no native link will state: every one, or with --links those
          that are not the target's own issues. "none" stays as written. "Not
          blocking:" moves to the end of ## Related or ## Relationships, else to a
          new ## Related. A block with nothing left goes. The rest of the draft
          keeps its bytes. Exits as check.

     deps-block.py links set <filed.toml> <N> <state>
  Replaces the state of one entry of the [blocked_by] table, that line only.
  exit 0  saved · 2 usage, or not one of STATES
       3  "deps-block: filed.toml: <what is wrong>" on stderr, the file unchanged

     deps-block.py links list <filed.toml>
  stdout  "filing" TAB <issue_num> TAB <backend> TAB <repo> TAB <target>, then per
          entry "link" TAB <N> TAB <state>; nothing without a [blocked_by] table.
  exit 0  read · 2 usage · 3 as links set, also for a value file.sh would not write
  Never 1, which is a Python crash. Both streams are UTF-8 with LF.
"""
from __future__ import annotations

import argparse
import importlib.util
import re
import stat
import sys
from pathlib import Path
from typing import NamedTuple

BLOCKED, NOT = "Blocked by:", "Not blocking:"
KEYS = {"blocked by": BLOCKED, "not blocking": NOT}
ROW = {BLOCKED: "blocked", NOT: "not"}
PLACEHOLDER = "<none, or a list"   # how the templates' value starts

BLANK = " \t\v\f\r"
HEADING_RE = re.compile(r"## Dependencies[ \t\v\f\r]*")
RELATED_RE = re.compile(r"## (?:Related|Relationships)[ \t\v\f\r]*")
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
NOT_LINKED = "Blocked by (not linked): "
# A link's state in filed.toml. "failed" can be retried; "refused" is final.
STATES = re.compile(r"pending|linked|failed \(exit [1-9][0-9]{0,2}\)|refused \((?:permission denied|unsupported)\)")
# What `links list` takes from a filed.toml: a github filing, or disk's label.
_PART = r"(?!\.{1,2}(?:/|$))[A-Za-z0-9._-]+"
FILING = {"issue_num": re.compile(r"[1-9][0-9]{0,17}"), "backend": re.compile(r"github|[Dd][Ii][Ss][Kk]"),
          "repo": re.compile(rf"(?!-)(?:{_PART}/)?{_PART}/{_PART}"), "target": re.compile(r"origin|fork")}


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
    number: str     # its number when it is the filing target's own issue, else ""


class Value(NamedTuple):
    key: str
    parts: list     # the value's text, one string per line
    lines: list     # the numbers of those lines; the first is the key's


class Block(NamedTuple):
    heading: int    # the heading's line
    end: int        # the last line before the next heading, or before a comment left open
    values: dict    # Value by key
    related: int    # the last line with text of the first ## Related, or 0


_loaded: dict[str, object] = {}


def _sibling(name: str):
    """A module of this folder: wbs-import.py is the one home of the reference
    forms, _toml.py of the TOML parser and the replace that Windows may refuse."""
    if name not in _loaded:
        spec = importlib.util.spec_from_file_location(name.replace("-", "_"), Path(__file__).resolve().parent / f"{name}.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        _loaded[name] = module
    return _loaded[name]


# --- the block ---------------------------------------------------------------------

def _stray(line: int, text: str) -> Refusal:
    if BULLET_RE.match(text):
        return Refusal(line, "a bullet list is not read; put the entries on the Blocked by: line, separated by commas")
    if KEYLIKE_RE.match(text):
        return Refusal(line, "an unknown key; only Blocked by: and Not blocking: are read, each at the start of a line")
    return Refusal(line, "text that belongs to no key; start a line with Blocked by: or Not blocking:, "
                         "without markup, or indent it to continue the line above")


def _scan(text: str) -> Block | None:
    """The live block, or None without one."""
    heading = 0          # line of the live heading
    inblock = comment = fence = False
    hidden_c = hidden_f = 0   # a heading inside the open comment, the open fence
    comment_at = fence_at = 0   # the line that opened each
    values: dict[str, Value] = {}
    last = None
    end = 0              # the block's last line, once a heading follows it
    related = filled = 0   # ## Related: its last line with text, and once a heading follows, for good
    lines = text.split("\n")
    stop = len(lines) - (lines[-1] == "")
    for n, raw in enumerate(lines, start=1):
        line = raw.rstrip("\r")
        if line.startswith("## Comments ("):
            stop = n - 1
            break
        if not comment and not fence and ANY_HEADING_RE.match(line):
            if heading and not end:
                end = n - 1
            filled = filled or related
            related = n if not filled and RELATED_RE.fullmatch(line) else 0
        elif related and line.strip(BLANK):
            related = n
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
                raise Refusal(n, f"a second {name} line; the first is on line {values[name].lines[0]}")
            last = values[name] = Value(name, [key.group(2)], [n])
        elif line[0] in " \t" and last and not BULLET_RE.match(body):
            last.parts.append(body)
            last.lines.append(n)
        else:
            raise _stray(n, body)
    inside = "the ## Dependencies heading is inside a"
    if not heading and hidden_c:
        raise Refusal(hidden_c, f"{inside} comment that line {comment_at} opens and nothing closes; "
                                f"close it above the heading, or on line {comment_at} when it is only text")
    if not heading and hidden_f:
        raise Refusal(hidden_f, f"{inside} code fence that line {fence_at} opens and nothing closes; close it above the heading")
    if not heading:
        return None
    # Lines put below an open comment or fence would be hidden by it. Only a comment can
    # be open inside the block; it hides the rest of the draft, which is not the block's.
    return Block(heading, end or (comment_at - 1 if comment else stop), values, filled or (0 if comment or fence else related))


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
        raise Refusal(value.lines[0], f"{value.key} has an unclosed parenthesis")
    return out + [text[start:].strip()]


def _reference(ref: str, backend: str, repo: str) -> tuple[str, tuple] | None:
    """The reference's form and identity, or None when it is no reference."""
    imp = _sibling("wbs-import")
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
    key, line = value.key, value.lines[0]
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
        return [Entry(key, "none", "-", "", line, ("none",), "")]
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
        own = ("disk",) if backend == "disk" else ("repo", repo.casefold())
        number = identity[-1] if identity[:-1] == own and own[-1] else ""
        out.append(Entry(key, form, ref, reason, line, identity, number))
    return out


def parse(text: str, backend: str = "", repo: str = "", slug: str = "") -> list[Entry] | None:
    """The block's entries in draft order; None without a live block. Raises Refusal.

    backend and repo are the filing target's: they say which spellings name one
    issue. slug is the capture's own, which it may not name."""
    block = _scan(text)
    return None if block is None else _parse(block, backend, repo, slug)


def _parse(block: Block, backend: str, repo: str, slug: str) -> list[Entry]:
    if BLOCKED not in block.values:
        raise Refusal(block.heading, "the ## Dependencies block has no Blocked by: line")
    by_key = {key: _entries(v, backend, repo, slug) for key, v in block.values.items()}
    blockers = {entry.identity: j for j, entry in enumerate(by_key[BLOCKED], start=1)}
    for k, entry in enumerate(by_key.get(NOT, []), start=1):
        if entry.identity in blockers:
            raise Refusal(entry.line, f"{NOT} entry {k} is also entry {blockers[entry.identity]} of {BLOCKED}")
    return [e for entries in by_key.values() for e in entries]


# --- the filed body ------------------------------------------------------------------

def render(text: str, backend: str = "", repo: str = "", slug: str = "", links: bool = False) -> str | None:
    """The body to file, as the CLI text above says; None without a live block."""
    block = _scan(text)
    if block is None:
        return None
    entries = _parse(block, backend, repo, slug)
    blocked = [e for e in entries if e.key == BLOCKED]
    lines = text.split("\n")
    ended = lines[-1] == ""      # the draft ends with a newline
    if ended:
        lines.pop()
    cr = "\r" if lines[block.heading - 1].endswith("\r") else ""
    drop: set[int] = set()
    keep = blocked[0].form == "none"
    if not keep:
        first, *more = block.values[BLOCKED].lines
        drop.update(more)
        stay = [e.ref for e in blocked if not (links and e.number)]
        keep = bool(stay)
        lines[first - 1] = NOT_LINKED + ", ".join(stay) + cr
    moved = []
    if NOT in block.values:
        at = block.values[NOT].lines
        moved = [lines[n - 1].rstrip("\r") + cr for n in at]
        drop.update(at)
    if not keep:
        drop.update(range(block.heading, block.end + 1))
    home = block.related or block.end
    out: list[str] = []
    for n, line in enumerate(lines, start=1):
        if n not in drop:
            out.append(line)
        if not moved or n != home:
            continue
        if out and out[-1].strip(BLANK) and (keep or block.related):
            out.append(cr)
        out += moved if block.related else ["## Related" + cr] + moved
        if n < len(lines) and lines[n].strip(BLANK):
            out.append(cr)
    if not ended and out:
        out[-1] = out[-1].rstrip("\r")
    return "\n".join(out) + ("\n" if ended else "")


# --- the links of a filed capture ----------------------------------------------------

class BadRecord(Exception):
    """What is wrong with a filed.toml. Never a quotation from it."""


def _record(raw: str) -> dict:
    try:
        return _sibling("_toml").tomllib.loads(raw)
    except ImportError:
        raise BadRecord("this Python has no TOML reader") from None
    except ValueError:
        raise BadRecord("it is not TOML") from None


def _read_record(path: Path) -> str:
    try:
        return path.read_bytes().decode("utf-8")
    except OSError:
        raise BadRecord("it cannot be read") from None
    except ValueError:
        raise BadRecord("it is not TOML") from None


def list_links(path: Path) -> str:
    """The filing and its links as rows. file.sh puts these values on a command
    line, so each must have the shape it wrote."""
    record = _record(_read_record(path))
    if "blocked_by" not in record:
        return ""
    if not isinstance(record["blocked_by"], dict):
        raise BadRecord("its blocked_by is not a table")
    disk = str(record.get("backend")).lower() == "disk"
    shapes = {**FILING, "repo": re.compile("disk")} if disk else FILING
    row = ["filing"]
    for key, shape in shapes.items():
        value = record.get(key)
        if not (isinstance(value, str) and shape.fullmatch(value)):
            raise BadRecord(f"its {key} is missing or malformed")
        row.append(value)
    rows = [row]
    for number, state in record["blocked_by"].items():
        if not NUMBER_RE.fullmatch(number):
            raise BadRecord("a link's issue number is malformed")
        if not (isinstance(state, str) and STATES.fullmatch(state)):
            raise BadRecord(f"the state of the link to #{number} is malformed")
        rows.append(["link", number, state])
    return "".join("\t".join(r) + "\n" for r in rows)


def set_link(path: Path, number: str, state: str) -> None:
    """Replace one state. Every other byte stays: the file has a comment, which a
    parse and dump would lose. Two runs at once can lose a state; the link is then
    written again, and that is harmless."""
    raw = _read_record(path)
    want = _record(raw)
    table = want.get("blocked_by")
    if not isinstance(table, dict):
        raise BadRecord("it has no [blocked_by] table")
    if number not in table:
        raise BadRecord(f"it records no link to #{number}")
    table[number] = state
    row = re.compile(rf'^"{number}" = "[^"\\\n]*"', re.MULTILINE)
    new, hits = row.subn(lambda _: f'"{number}" = "{state}"', raw)
    if hits != 1 or _record(new) != want:
        raise BadRecord(f"the entry for #{number} is not on a line of its own")
    # One fixed name: the next call overwrites what a killed one left.
    tmp = path.with_name(f".{path.name}.tmp")
    try:
        tmp.write_bytes(new.encode("utf-8"))
        tmp.chmod(stat.S_IMODE(path.stat().st_mode))
        _sibling("_toml")._retry_windows_share(lambda: tmp.replace(path))
    except OSError:
        try:
            tmp.unlink()
        except OSError:
            pass
        raise BadRecord("it cannot be written") from None


# --- the command line ----------------------------------------------------------------

def _put(stream, text: str) -> None:
    stream.buffer.write(text.encode("utf-8", "surrogateescape"))
    stream.flush()


def _arguments(argv: list[str]) -> argparse.Namespace:
    ap = argparse.ArgumentParser(prog="deps-block.py", allow_abbrev=False)
    verbs = ap.add_subparsers(dest="verb", required=True)
    for verb in ("check", "render"):
        sub = verbs.add_parser(verb, allow_abbrev=False)
        sub.add_argument("draft")
        for flag in ("--repo", "--backend", "--slug"):
            sub.add_argument(flag, default="")
        if verb == "render":
            sub.add_argument("--links", action="store_true")
    links = verbs.add_parser("links", allow_abbrev=False).add_subparsers(dest="action", required=True)
    links.add_parser("list", allow_abbrev=False).add_argument("filed")
    one = links.add_parser("set", allow_abbrev=False)
    for name in ("filed", "number", "state"):
        one.add_argument(name)
    args = ap.parse_args(argv)
    if args.verb == "links" and args.action == "set" and not (NUMBER_RE.fullmatch(args.number) and STATES.fullmatch(args.state)):
        ap.error("links set takes an issue number and one of the states")
    return args


def _links(args: argparse.Namespace) -> int:
    try:
        if args.action == "list":
            _put(sys.stdout, list_links(Path(args.filed)))
        else:
            set_link(Path(args.filed), args.number, args.state)
    except BadRecord as why:
        _put(sys.stderr, f"deps-block: filed.toml: {why}\n")
        return 3
    return 0


def main(argv: list[str]) -> int:
    args = _arguments(argv)
    if args.verb == "links":
        return _links(args)
    try:
        text = Path(args.draft).read_bytes().decode("utf-8", "surrogateescape")
    except (OSError, ValueError):
        _put(sys.stderr, "deps-block: cannot read the draft\n")
        return 2
    target = (args.backend, args.repo, args.slug)
    try:
        if args.verb == "render":
            out = render(text, *target, links=args.links)
        else:
            entries = parse(text, *target)
            out = None if entries is None else "".join(
                f"{ROW[e.key]}\t{e.form}\t{e.ref}\t{e.line}\t{int(bool(e.number))}\t{e.number or '-'}\n" for e in entries)
    except Refusal as why:
        _put(sys.stderr, f"deps-block: line {why.line}: {why.text}\n")
        return 3
    if out is None:
        return 4
    _put(sys.stdout, out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
