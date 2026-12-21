"""#1241: the carry rules for a delta-mode preship re-verification.

Usage: python3 -I preship-delta-check.py list --report <file> --records <file>
           --changes <file> --from-tree <file> --pin-tree <file> --idir <file>
           --prefix <path> --from <sha> --pin <sha>

Every option is required, once, in any order:
  --report     the bound report;
  --records    preship_report_parse's stdout for that report;
  --changes    the caller's change list from <from> to <pin>;
  --from-tree  `git ls-tree -r -z --full-tree --name-only <from>`;
  --pin-tree   the same listing for <pin>;
  --idir       the files under the issue directory, relative paths, NUL-ended;
               preship.md is always one of them, listed or not;
  --prefix     the issue directory's repo-relative path, '' when it lies outside
               the tree;
  --from, --pin  the two commits, 40 (or 64) lowercase hex.
The four lists are NUL-terminated, as git -z writes them; a non-empty list that
does not end in NUL is refused. Every file is read as bytes. This script runs no
git and no parser of its own: it judges what the caller hands it.

list prints `<section> <label>` (the parser's label) for each section 1 or 2
item whose entry may be carried, in file order, and exits 0. Exit 2 is a usage
or I/O error, or any uncaught exception, with a reason on stderr and nothing on
stdout; a caller reads stdout ONLY on exit 0.

An item's entry (read_items):
  - a plain item: its lines from the `### ` line through its evidence line, when
    the parser records exactly one evidence line for it, of its section's kind
    (1 `tests:`, 2 `fix files:`), and only blank lines follow that line;
  - a carried item (its first non-blank line after the `### ` line is
    `carried from <sha40>` at column 0): the content of the fence that the next
    non-blank line opens, when the fence is closed by the parser's rule, starts
    with the item's own `### ` line, ends with an evidence line of the section's
    kind, and only blank lines follow its closing line.
Any other item has no entry and is never carried. An entry is its lines joined by
LF, each without its one trailing CR, and with no final LF; on an LF report a
plain entry is the report's own bytes.

carriable(section, entry, ctx) is the one judge: list calls it here and the
post-check calls it on the entries an artifact carries. It returns None, or the
first reason in this order:
  1. paths, each in the evidence line's order:
       <path> is not tracked at <sha7>      (<from> first, then <pin>)
       <path> is in the issue directory
       <path> changed since <from7>
  2. holds a fence                          (a line the parser opens a fence on)
     holds a Verdict line                   (`Verdict:` or `**Verdict:` at column 0)
     holds more than its tests line         (section 1: between the `### ` line and
                                             the tests line, at most one non-blank
                                             line, and it is exactly `PASS.`)
  3. mentions, in each token of the entry above its evidence line, in text order
     (Context.mentions: a token that is no mention whole is split on characters
     a path never holds, and any tracked-extension file name inside is one):
       mentions the issue-directory file <token>
       <token> names <k> tracked paths      (k is 0, or 2 and more)
       mentions <path>, which fix files omits      (section 2)
"""

import collections
import os
import re
import sys

USAGE = ("usage: preship-delta-check.py list --report <file> --records <file>"
         " --changes <file> --from-tree <file> --pin-tree <file> --idir <file>"
         " --prefix <path> --from <sha> --pin <sha>")
LIST_OPTIONS = ("report", "records", "changes", "from-tree", "pin-tree", "idir",
                "prefix", "from", "pin")

# section -> (the parser's evidence kind, the evidence line's prefix)
EVIDENCE = {1: (b"tests", b"tests: "), 2: (b"fix-files", b"fix files: ")}
ALWAYS_IDIR = b"preship.md"

BLANK = re.compile(rb"[ \t]*")
CARRIED = re.compile(rb"carried from ([0-9a-f]{40})")
# scripts/lib/preship-report.sh's fence opener: up to three spaces, then a run
# of three or more backticks or tildes.
FENCE = re.compile(rb" ? ? ?(`{3,}|~{3,})")
PASS_LINE = re.compile(rb"PASS\.")
VERDICT = re.compile(rb"(\*\*)?Verdict:")
# a line reference after a path: :12, :12-14 (or an en dash), :12,30, :12:5, or a
# #L12 / #L12-L20 anchor
LINE_REF = re.compile(rb"(:[0-9]+((-|\xe2\x80\x93)[0-9]+|(,[0-9]+)+|:[0-9]+)?"
                      rb"|#L[0-9]+(-L?[0-9]+)?)\Z")
# curly quotes and en/em dashes at either end of a token (UTF-8)
EDGE = re.compile(rb"\A(\xe2\x80[\x93\x94\x98\x99\x9c\x9d])+"
                  rb"|(\xe2\x80[\x93\x94\x98\x99\x9c\x9d])+\Z")
POSSESSIVE = re.compile(rb"('|\xe2\x80\x99)s\Z")
# what can't sit in a path piece; a token is split on it when it is no mention whole
NON_PATH = re.compile(rb"[^A-Za-z0-9_./+-]+")
SHA = re.compile(r"[0-9a-f]{40}([0-9a-f]{24})?")
CTL = re.compile(rb"[\x00-\x1f\x7f]")
STRIP = b"`'\"()[]{}<>,;:!?*"

Item = collections.namedtuple("Item", "section label start end entry carried_from")


class Usage(Exception):
    pass


def _lines(text):
    """Lines as the parser reads them: split on LF, one trailing CR dropped."""
    return [ln[:-1] if ln.endswith(b"\r") else ln for ln in text.split(b"\n")]


def _blank(line):
    return BLANK.fullmatch(line) is not None


def _show(raw):
    """Bytes from a report, for a reason: a control character prints as ?."""
    return CTL.sub(b"?", raw).decode("utf-8", "replace")


# ---- fences, by the parser's rules ----------------------------------------------

def fence_open(line):
    """(character, run length) when the parser opens a fence on this line.

    A backtick run with a backtick later on the line is inline code, not a fence.
    """
    m = FENCE.match(line)
    if m is None:
        return None
    run = m.group(1)
    if run[:1] == b"`" and b"`" in line[m.end():]:
        return None
    return run[:1], len(run)


def fence_close(line, char, length):
    """True when this line closes a fence opened by `length` of `char`: up to three
    spaces, the same character at least as many times, then only blanks."""
    n = 0
    while n < 3 and line[n:n + 1] == b" ":
        n += 1
    rest = line[n:].lstrip(char)
    return len(line) - n - len(rest) >= length and _blank(rest)


# ---- the entry reader -------------------------------------------------------------

def read_records(data):
    """The item and evidence records of preship_report_parse's output.

    Returns (items, evidence): (section, start, end, label) and
    (section, kind, start, end, item start or None).
    """
    items, evidence = [], []
    for line in data.split(b"\n"):
        if line.startswith(b"item "):
            f = line.split(b" ", 4)
            if len(f) != 5:
                raise ValueError("unreadable item record")
            items.append((int(f[1]), int(f[2]), int(f[3]), f[4]))
        elif line.startswith(b"evidence "):
            f = line.split(b" ", 6)
            if len(f) != 7:
                raise ValueError("unreadable evidence record")
            evidence.append((int(f[1]), f[2], int(f[3]), int(f[4]),
                             None if f[5] == b"-" else int(f[5])))
    return items, evidence


def carried_excerpt(item):
    """Read a carried item (its bytes, from its `### ` line).

    None unless the first non-blank line after the heading is
    `carried from <sha40>`. Else (sha, excerpt, rest): excerpt is the content
    of the fence the next non-blank line opens, as lines, or None when that
    line opens no fence or the fence is never closed; rest is the lines after
    the closing line.
    """
    lines = _lines(item)
    at = 1
    while at < len(lines) and _blank(lines[at]):
        at += 1
    m = CARRIED.fullmatch(lines[at]) if at < len(lines) else None
    if m is None:
        return None
    at += 1
    while at < len(lines) and _blank(lines[at]):
        at += 1
    opened = fence_open(lines[at]) if at < len(lines) else None
    if opened is not None:
        for end in range(at + 1, len(lines)):
            if fence_close(lines[end], opened[0], opened[1]):
                return m.group(1), lines[at + 1:end], lines[end + 1:]
    return m.group(1), None, []


def _entry(report, section, start, end, own):
    """(entry or None, carried-from sha or None) for one item."""
    kind, prefix = EVIDENCE[section]
    carried = carried_excerpt(report[start:end])
    if carried is not None:
        sha, excerpt, rest = carried
        heading = _lines(report[start:end])[0]
        if (excerpt is None or len(excerpt) < 2 or excerpt[0] != heading
                or not excerpt[-1].startswith(prefix)
                or not all(_blank(ln) for ln in rest)):
            return None, sha
        return b"\n".join(excerpt), sha
    if len(own) != 1:
        return None, None
    e_section, e_kind, e_start, e_end, _item = own[0]
    if e_section != section or e_kind != kind:
        return None, None
    if not (start < e_start < e_end <= end
            and report[e_start:e_end].startswith(prefix)):
        raise ValueError("the records do not describe this report"
                         " (evidence at byte %d)" % e_start)
    if not all(_blank(ln) for ln in _lines(report[e_end:end])):
        return None, None
    return b"\n".join(_lines(report[start:e_end])), None


def read_items(report, records):
    """The section 1 and 2 items of a report, in file order, each with its entry.

    `records` is preship_report_parse's output for `report`. Item.entry is None
    when the item has none; Item.carried_from is the sha of a carried item's
    `carried from` line (also when its fence gives no entry), else None.
    """
    items, evidence = read_records(records)
    out = []
    for section, start, end, label in sorted(items, key=lambda r: r[1]):
        if (section not in EVIDENCE or not 0 <= start < end <= len(report)
                or report[start:start + 4] != b"### "):
            raise ValueError("the records do not describe this report"
                             " (item at byte %d)" % start)
        own = [e for e in evidence if e[4] == start]
        entry, sha = _entry(report, section, start, end, own)
        out.append(Item(section, label, start, end, entry, sha))
    return out


# ---- the judge --------------------------------------------------------------------

def _ext(name):
    stem, dot, ext = name.rpartition(b".")
    return ext if dot and stem and ext else None


def _sha7(sha):
    return (sha.decode("ascii") if isinstance(sha, bytes) else sha)[:7]


class Context(object):
    """What carriable() judges an entry against.

    from_sha and pin_sha are hex, str or bytes; the two listings, the change
    list and the issue-directory file set are iterables of paths (bytes);
    prefix is the issue directory's repo-relative path (bytes), empty when it
    lies outside the tree. preship.md is always an issue-directory name.
    """

    def __init__(self, from_sha, pin_sha, from_paths, pin_paths, changes, idir, prefix):
        self.from7, self.pin7 = _sha7(from_sha), _sha7(pin_sha)
        self.from_paths, self.pin_paths = frozenset(from_paths), frozenset(pin_paths)
        self.changes = frozenset(changes)
        self.prefix = prefix.rstrip(b"/")
        self.idir_names = {p.rsplit(b"/", 1)[-1] for p in idir} | {ALWAYS_IDIR}
        self.tracked = self.from_paths | self.pin_paths
        self.tops = {p.split(b"/", 1)[0] for p in self.tracked}
        self.exts, self.by_name = set(), {}
        for path in sorted(self.tracked):
            name = path.rsplit(b"/", 1)[-1]
            self.by_name.setdefault(name, []).append(path)
            if _ext(name):
                self.exts.add(_ext(name))
        # a file name with a tracked extension inside a path piece, not followed
        # by a letter or digit: tool.sh in tool.sh-based, _tool.sh_ or tool.sh/
        self.named = re.compile(
            rb"[A-Za-z0-9_+./-]*[A-Za-z0-9_+-]\.(?:"
            + b"|".join(re.escape(e) for e in sorted(self.exts, key=len, reverse=True))
            + rb")(?![A-Za-z0-9])") if self.exts else None

    def in_issue_dir(self, path):
        return bool(self.prefix) and (path == self.prefix
                                      or path.startswith(self.prefix + b"/"))

    def is_mention(self, token):
        """A token that looks like a file of this tree (answer Q4)."""
        if _ext(token.rsplit(b"/", 1)[-1]) in self.exts:
            return True
        return b"/" in token and token.split(b"/", 1)[0] in self.tops

    def _named(self, token):
        return (self.is_mention(token)
                or token.rsplit(b"/", 1)[-1] in self.idir_names)

    def mentions(self, raw):
        """The mentions in a whitespace-split token, in text order.

        The cleaned token, when it is a mention or an issue-directory name.
        Otherwise it fails closed: the token is split on characters a path
        never holds, and each piece that is a mention, or each tracked-extension
        file name inside a piece, is one (a name cut of its leading _ when only
        that form resolves).
        """
        token = clean_token(raw)
        if not token:
            return []
        if self._named(token):
            return [token]
        found = []
        for piece in NON_PATH.split(token):
            piece = clean_token(piece)
            if not piece:
                continue
            if self._named(piece):
                found.append(piece)
                continue
            for m in (self.named.finditer(piece) if self.named else ()):
                name = m.group(0)
                bare = name.lstrip(b"_-.")
                if bare != name and not self._named_resolves(name) and (
                        self._named_resolves(bare)
                        or bare.rsplit(b"/", 1)[-1] in self.idir_names):
                    name = bare
                found.append(name)
        return found

    def _named_resolves(self, token):
        return (token.rsplit(b"/", 1)[-1] in self.idir_names
                or self.resolve(token)[1] > 0)

    def resolve(self, token):
        """(path or None, how many tracked paths the mention names)."""
        if token in self.tracked:
            return token, 1
        named = [] if b"/" in token else self.by_name.get(token, [])
        return (named[0] if len(named) == 1 else None), len(named)


def split_tests(payload):
    """[(path, test name)] of a `tests:` payload.

    It splits on '; '; a segment with no '::' belongs to the name before it; the
    path is the text before the first '::'. The name is empty when the payload
    gives none.
    """
    tests = []
    for segment in payload.split(b"; "):
        if tests and b"::" not in segment:
            tests[-1] += b"; " + segment
        else:
            tests.append(segment)
    return [t.partition(b"::")[::2] for t in tests]


def clean_token(token):
    """A whitespace-split token, as the mention rule reads it.

    Punctuation, curly quotes, dashes, a possessive 's and a trailing period are
    cut from its ends until none is left, then a test name and a line reference.
    """
    while True:
        cut = EDGE.sub(b"", token.strip(STRIP))
        cut = POSSESSIVE.sub(b"", cut)
        if cut.endswith(b"."):
            cut = cut[:-1]
        if cut == token:
            break
        token = cut
    token = LINE_REF.sub(b"", token.split(b"::", 1)[0])
    return token[2:] if token.startswith(b"./") else token


def carriable(section, entry, ctx):
    """None when the entry may be carried, else the first reason (module docstring).

    `section` is 1 or 2; `entry` is an entry as read_items gives it.
    """
    if section not in EVIDENCE:
        raise ValueError("section %r carries no items" % (section,))
    prefix = EVIDENCE[section][1]
    lines = _lines(entry)
    if (len(lines) < 2 or not lines[0].startswith(b"### ")
            or not lines[-1].startswith(prefix)):
        raise ValueError("not an entry of section %d" % section)
    payload = lines[-1][len(prefix):]
    if section == 1:
        paths = [path for path, _name in split_tests(payload)]
    else:
        paths = payload.split(b", ")
    for path in paths:
        if path not in ctx.from_paths:
            return "%s is not tracked at %s" % (_show(path), ctx.from7)
        if path not in ctx.pin_paths:
            return "%s is not tracked at %s" % (_show(path), ctx.pin7)
        if ctx.in_issue_dir(path):
            return "%s is in the issue directory" % _show(path)
        if path in ctx.changes:
            return "%s changed since %s" % (_show(path), ctx.from7)

    inner = lines[1:-1]
    if any(fence_open(ln) for ln in inner):
        return "holds a fence"
    if any(VERDICT.match(ln) for ln in inner):
        return "holds a Verdict line"
    if section == 1:
        said = [ln for ln in inner if not _blank(ln)]
        if len(said) > 1 or (said and not PASS_LINE.fullmatch(said[0])):
            return "holds more than its tests line"

    for line in lines[:-1]:
        for token in (t for raw in line.split() for t in ctx.mentions(raw)):
            if token.rsplit(b"/", 1)[-1] in ctx.idir_names:
                return "mentions the issue-directory file %s" % _show(token)
            path, count = ctx.resolve(token)
            if count != 1:
                return "%s names %d tracked paths" % (_show(token), count)
            if section == 2 and path not in paths:
                return "mentions %s, which fix files omits" % _show(path)
    return None


# ---- the command line -------------------------------------------------------------

def nul_list(data, what):
    """The paths of a NUL-terminated list, as git -z writes one."""
    if data and not data.endswith(b"\0"):
        raise ValueError("%s is not a NUL-terminated list" % what)
    return [p for p in data.split(b"\0") if p]


def _read(path):
    with open(path, "rb") as f:
        return f.read()


def _options(argv, names):
    """{name: value} from `--name value` pairs: every name once, no other."""
    given = dict(zip(argv[0::2], argv[1::2]))
    if len(argv) != 2 * len(names) or set(given) != set("--" + n for n in names):
        raise Usage()
    return dict((n, given["--" + n]) for n in names)


def _context(opts):
    for name in ("from", "pin"):
        if SHA.fullmatch(opts[name]) is None:
            raise Usage()
    return Context(opts["from"], opts["pin"],
                   nul_list(_read(opts["from-tree"]), "--from-tree"),
                   nul_list(_read(opts["pin-tree"]), "--pin-tree"),
                   nul_list(_read(opts["changes"]), "--changes"),
                   nul_list(_read(opts["idir"]), "--idir"),
                   os.fsencode(opts["prefix"]))


def list_carriable(opts):
    """The list entry's stdout: one `<section> <label>` line per carriable item."""
    ctx = _context(opts)
    out = []
    for item in read_items(_read(opts["report"]), _read(opts["records"])):
        if item.entry is not None and carriable(item.section, item.entry, ctx) is None:
            out.append(b"%d %s\n" % (item.section, item.label))
    return b"".join(out)


def main(argv):
    try:
        if argv[:1] != ["list"]:
            raise Usage()
        out = list_carriable(_options(argv[1:], LIST_OPTIONS))
        sys.stdout.buffer.write(out)
        sys.stdout.buffer.flush()
        return 0
    except Usage:
        print(USAGE, file=sys.stderr)
        return 2
    except Exception as e:  # noqa: BLE001 - any failure is "could not list"
        print("preship-delta-check: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
