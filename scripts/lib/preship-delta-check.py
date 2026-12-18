"""#1241: the carry rules for a delta-mode preship re-verification.

Usage: python3 -I preship-delta-check.py list --report <file> --records <file>
           --changes <file> --from-tree <file> --pin-tree <file> --idir <file>
           --prefix <path> --from <sha> --pin <sha>
       python3 -I preship-delta-check.py check --delta <file> --artifact <file>
           --artifact-records <file> --report <file> --records <file>
           --from-tree <file> --pin-tree <file> --prefix <path>

list's options. Every option is required, once, in any order:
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

A carry claim is a line of an item outside a fence, its `### ` line and its
evidence line included, that holds the words `carried from` anywhere on it: in
any case, with any run of white space between the two words (a no-break space
too), and no letter or digit right after them (`carried fromage` is not the
words; `miscarried from` holds them). A carried item holds exactly one, its
`carried from <sha40>` line (its excerpt, an entry, holds none), and a plain
item holds none: an item that claims a carry in any other way (`PASS, carried
from the last full run.`, an indented or bulleted line, a suffix on its `### `
line, a test named with the words) has no entry. Only a fence keeps the words
from claiming. In an artifact the words claim outside an item too: check's rule
2 refuses them on any line that no item holds. list reads items only.

carriable(section, entry, ctx) is the one judge: list calls it here and check
calls it on the entries an artifact carries. It returns None, or the first
reason in this order:
  1. paths, each in the evidence line's order:
       <path> is not tracked at <sha7>      (<from> first, then <pin>)
       <path> is in the issue directory
       <path> changed since <from7>
     then, section 1, each test in that order: what the batched run can never
     show (check's rule 8), so list prints no item check must refuse:
       unknown test kind <path>             (neither .bats nor .py)
       no test name for <path>              (nothing after <path>::)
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

check is the post-check of a delta run. --artifact is the report the run wrote
and --artifact-records the parser's records for it; --report and --records are
the bound report's; --delta is the .preship-delta the mode decider wrote
(scripts/lib/preship-delta.sh), whose two commits, change list and
issue-directory file set are the ones list judged with; the two listings are
taken again for those two commits. It prints one line and exits
  0  delta carried <c>/<n> criteria, <f>/<m> findings
  3  the reason the artifact is refused
and 2, with nothing on stdout, as list does. c and f count the section 1 and 2
items the artifact carries. n and m count those and the items it ran again that
have an entry: a heading with no evidence line (`### Rule 1a ...`) is not
counted. An artifact item is carried when it holds a carry claim (above), in
whatever form; an item that holds none was run again and is not judged. The
rules, in this order (the caller has found the bound report by the
file's hash, its rule 1). Each rule is put to every carried item, in file order,
before the next rule is; the first failure is the reason. <label> is the item's
`### ` text cut to 60 characters.
  2. artifact: <why>          the parser reads the artifact as unknown, or
                              records no section <k> for a k of 1 to 5
     artifact: section <k> heading claims a carry
                              a section's heading holds the words `carried
                              from`, read as a carry claim's are (the parser's
                              grammar takes a `(carried from <sha7>)` suffix):
                              a delta run carries by item, never by section
     artifact: line <n> claims a carry outside an item
                              line <n> of the artifact, counted from 1, holds
                              the words, outside a fence and outside every
                              item: above section 1, in a section's text above
                              its first item, in sections 3 to 5, or below
                              them. The first such line is named
  3. model <a> is not the bound report's <b>
  4. <label>: no closed excerpt
                              the item is not: its `### ` line, `carried from
                              <sha40>` at column 0, then a closed fence that
                              starts with that `### ` line (blank lines
                              between); or it holds a carry claim besides that
                              line. So a claim in any other form is refused
  5. <label>: excerpt is not a whole entry of section <n>
                              the fence's content is, byte for byte, no entry of
                              the bound report's section <n> (each side without
                              its CRs and its final LF)
  6. <label>: carried from <x7>, not <y7>
                              y is the bound report's Pinned head when the bound
                              item is plain, and that item's own `carried from`
                              SHA when it is carried: a carry of a carry keeps
                              the first SHA. An entry the bound report holds more
                              than once may be carried from any of its SHAs
  7. <label>: <reason>        carriable refuses the entry
  8. the batched run, for carried criteria:
     no Batched carried tests block
                              between section 1's heading and its first `### `
                              line there is not exactly one line `Batched carried
                              tests:` at column 0 outside a fence, with a closed
                              fence on the next non-blank line
     <label>: no passing line for <path>::<name>
                              .bats: of the block's lines that fully match
                              `(not )?ok <digits> <name>( # .*)?`, the name taken
                              literally, there is none, or one that is not the
                              plain `ok <digits> <name>`; .py: the same for
                              `<path>::<name> <WORD>( .*)?`, WORD one of pytest's
                              six result words, and any word but PASSED
     A test of any other kind is refused in rule 7: carriable names it,
     `<label>: unknown test kind <path>`.
"""

import collections
import os
import re
import sys

USAGE = ("usage: preship-delta-check.py list --report <file> --records <file>"
         " --changes <file> --from-tree <file> --pin-tree <file> --idir <file>"
         " --prefix <path> --from <sha> --pin <sha>\n"
         "       preship-delta-check.py check --delta <file> --artifact <file>"
         " --artifact-records <file> --report <file> --records <file>"
         " --from-tree <file> --pin-tree <file> --prefix <path>")
LIST_OPTIONS = ("report", "records", "changes", "from-tree", "pin-tree", "idir",
                "prefix", "from", "pin")
CHECK_OPTIONS = ("delta", "artifact", "artifact-records", "report", "records",
                 "from-tree", "pin-tree", "prefix")

# section -> (the parser's evidence kind, the evidence line's prefix)
EVIDENCE = {1: (b"tests", b"tests: "), 2: (b"fix-files", b"fix files: ")}
ALWAYS_IDIR = b"preship.md"
LABEL_MAX = 60          # a label in a reason of check

BLANK = re.compile(rb"[ \t]*")
CARRIED = re.compile(rb"carried from ([0-9a-f]{40})")
# The words of a carry claim (the module docstring), put to a line read as
# UTF-8: a str pattern's \s is every Unicode space, the no-break ones too.
CLAIM = re.compile(r"(?i)carried\s+from(?![0-9a-z])")
BATCHED = re.compile(rb"Batched carried tests:[ \t]*")
DIGITS = re.compile(rb"[0-9]+")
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
Delta = collections.namedtuple("Delta", "from_sha pin_sha base report carry changes idir")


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


def fence_at(lines, at):
    """The fence that lines[at] opens: (its content, the index after its closing
    line). None when that line opens no fence, or no later line closes it."""
    opened = fence_open(lines[at]) if at < len(lines) else None
    if opened is not None:
        for end in range(at + 1, len(lines)):
            if fence_close(lines[end], opened[0], opened[1]):
                return lines[at + 1:end], end + 1
    return None


def unfenced(lines):
    """(index, line) for each line outside a fence; a fence's own two lines are
    inside it, and so is every line after an opener that nothing closes."""
    at = 0
    while at < len(lines):
        if fence_open(lines[at]) is None:
            yield at, lines[at]
            at += 1
        else:
            fence = fence_at(lines, at)
            if fence is None:
                return
            at = fence[1]


# ---- the entry reader -------------------------------------------------------------

def claim(line):
    """True when the line holds the words of a carry claim, anywhere on it."""
    return CLAIM.search(line.decode("utf-8", "replace")) is not None


def claims(lines):
    """The indexes of the lines, outside a fence, that claim a carry."""
    return [at for at, line in unfenced(lines) if claim(line)]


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
    fence = fence_at(lines, at)
    if fence is None:
        return m.group(1), None, []
    return m.group(1), fence[0], lines[fence[1]:]


def _entry(report, section, start, end, own):
    """(entry or None, carried-from sha or None) for one item."""
    kind, prefix = EVIDENCE[section]
    lines = _lines(report[start:end])
    marks = claims(lines)
    carried = carried_excerpt(report[start:end])
    if carried is not None:
        sha, excerpt, rest = carried
        # len(marks) is 1 when the carried from line is the item's one claim;
        # the excerpt, an entry, holds none.
        if (excerpt is None or len(excerpt) < 2 or excerpt[0] != lines[0]
                or not excerpt[-1].startswith(prefix) or len(marks) != 1
                or claims(excerpt) or not all(_blank(ln) for ln in rest)):
            return None, sha
        return b"\n".join(excerpt), sha
    if marks or len(own) != 1:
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


def test_kind(path):
    """b"bats" or b"py", the two kinds of test whose result lines the batched
    run's block is read for (check's rule 8); None for any other path."""
    for kind in (b"bats", b"py"):
        if path.endswith(b"." + kind):
            return kind
    return None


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
    tests = split_tests(payload) if section == 1 else []
    if section == 1:
        paths = [path for path, _name in tests]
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
    for path, name in tests:
        if test_kind(path) is None:
            return "unknown test kind %s" % _show(path)
        if not name:
            return "no test name for %s" % _show(path)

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


# ---- the post-check ---------------------------------------------------------------

def read_delta(data):
    """The parts of a .preship-delta, version 1 (scripts/lib/preship-delta.sh)."""
    head = data.split(b"\n", 7)
    if len(head) != 8 or head[0] != b"preship-delta 1":
        raise ValueError(".preship-delta is not version 1")
    values = []
    for key, line in zip((b"from", b"pin", b"base", b"report", b"carry", b"paths"),
                         head[1:7]):
        name, _space, value = line.partition(b" ")
        if name != key or not value:
            raise ValueError(".preship-delta is not version 1")
        values.append(value)
    from_sha, pin_sha, base, report, carry, paths = values
    for key, sha in (("from", from_sha), ("pin", pin_sha)):
        if SHA.fullmatch(sha.decode("ascii", "replace")) is None:
            raise ValueError(".preship-delta's %s line names no commit" % key)
    for key, count in (("carry", carry), ("paths", paths)):
        if DIGITS.fullmatch(count) is None:
            raise ValueError(".preship-delta's %s line holds no count" % key)
    k, n = int(carry), int(paths)
    rest = head[7].split(b"\n", k)
    fields = rest[-1][:-1].split(b"\0")
    if (len(rest) != k + 1 or not rest[-1].endswith(b"\0") or len(fields) <= n
            or not fields[n].startswith(b"idir ")
            or DIGITS.fullmatch(fields[n][5:]) is None
            or len(fields) != n + 1 + int(fields[n][5:])):
        raise ValueError(".preship-delta's lists do not match its counts")
    return Delta(from_sha, pin_sha, base, report, rest[:k], fields[:n], fields[n + 1:])


def read_summary(data):
    """What check reads of preship_report_parse's output besides the items: the
    verdict, why, pinned and model values (each field's first line; pinned and
    model are - when absent) and {section number: (start, end)}."""
    out = {"pinned": b"-", "model": b"-", "sections": {}}
    seen = set()
    for line in data.split(b"\n"):
        key, _space, value = line.partition(b" ")
        if key in (b"verdict", b"why", b"pinned", b"model"):
            if key not in seen:
                seen.add(key)
                out[key.decode("ascii")] = value
        elif key == b"section":
            f = value.split(b" ")
            if len(f) != 4:
                raise ValueError("unreadable section record")
            out["sections"].setdefault(int(f[0]), (int(f[2]), int(f[3])))
    if "verdict" not in out:
        raise ValueError("the records hold no verdict line")
    return out


def _label(item):
    return _show(item.label)[:LABEL_MAX]


def _carry(text):
    """How an artifact item (its bytes) carries: None when it was run again, else
    (sha, excerpt); the excerpt is None when the item is not in the carried form."""
    lines = _lines(text)
    marks = claims(lines)
    if not marks:
        return None
    read = carried_excerpt(text)
    if read is None or len(marks) != 1 or not read[1] or read[1][0] != lines[0]:
        return None, None
    return read[0], b"\n".join(read[1])


def claim_outside(artifact, items):
    """The number, from 1, of the artifact's first line that claims a carry
    outside every item (and outside a fence), or None."""
    at = 0
    for start, end in sorted((i.start, i.end) for i in items) + [(len(artifact),) * 2]:
        marks = claims(_lines(artifact[at:start]))
        if marks:
            return artifact[:at].count(b"\n") + marks[0] + 1
        at = end
    return None


def batched_block(artifact, section, items):
    """The lines of the batched run's block in the artifact, or None when it has
    no such block. section is section 1's (start, end); the block lies between
    that section's heading and the first of its items."""
    first = min([item.start for item in items if item.section == 1] + [section[1]])
    lines = _lines(artifact[section[0]:first])[1:]
    marks = [at for at, line in unfenced(lines) if BATCHED.fullmatch(line)]
    if len(marks) != 1:
        return None
    at = marks[0] + 1
    while at < len(lines) and _blank(lines[at]):
        at += 1
    fence = fence_at(lines, at)
    return None if fence is None else fence[0]


def passed(block, path, name):
    """True when the batched run's block shows the test passing: at least one
    result line of the test, and none of them any other result. A test of no
    known kind, or with no name, never passes (carriable has refused it)."""
    kind = test_kind(path)
    if kind is None or not name:
        return False
    if kind == b"bats":
        line = re.compile(rb"(not )?ok [0-9]+ " + re.escape(name) + rb"( # .*)?")
    else:
        line = re.compile(re.escape(path + b"::" + name)
                          + rb" (PASSED|FAILED|ERROR|SKIPPED|XFAIL|XPASS)( .*)?")
    seen = 0
    for text in block:
        m = line.fullmatch(text)
        if m is None:
            continue
        if kind == b"bats":
            plain = m.group(1) is None and m.group(2) is None
        else:
            plain = m.group(1) == b"PASSED"
        if not plain:
            return False
        seen += 1
    return seen > 0


def check_artifact(artifact, artifact_records, bound, bound_records, ctx):
    """Judge a delta run's artifact against the bound report (module docstring,
    rules 2 to 8). Returns (True, (c, n, f, m)) or (False, the reason)."""
    art = read_summary(artifact_records)
    if art["verdict"] == b"unknown":
        return False, "artifact: %s" % _show(art.get("why", b"unknown"))
    for number in range(1, 6):
        if number not in art["sections"]:
            return False, "artifact: missing section %d" % number
    for number in range(1, 6):
        heading = artifact[art["sections"][number][0]:].split(b"\n", 1)[0]
        if claim(heading):
            return False, "artifact: section %d heading claims a carry" % number
    items = read_items(artifact, artifact_records)
    line = claim_outside(artifact, items)
    if line is not None:
        return False, "artifact: line %d claims a carry outside an item" % line
    was = read_summary(bound_records)
    if art["model"] != was["model"]:
        return False, "model %s is not the bound report's %s" % (
            _show(art["model"]), _show(was["model"]))

    entries = [b for b in read_items(bound, bound_records) if b.entry is not None]
    carried = []
    for item in items:
        carry = _carry(artifact[item.start:item.end])
        if carry is None:
            continue
        if carry[1] is None:
            return False, "%s: no closed excerpt" % _label(item)
        carried.append((item, carry[0], carry[1]))
    stands = []
    for item, _sha, excerpt in carried:
        same = [b for b in entries if b.section == item.section and b.entry == excerpt]
        if not same:
            return False, "%s: excerpt is not a whole entry of section %d" % (
                _label(item), item.section)
        stands.append([b.carried_from or was["pinned"] for b in same])
    for (item, sha, _excerpt), shas in zip(carried, stands):
        if sha not in shas:
            return False, "%s: carried from %s, not %s" % (
                _label(item), _sha7(sha), _sha7(shas[0]))
    for item, _sha, excerpt in carried:
        reason = carriable(item.section, excerpt, ctx)
        if reason is not None:
            return False, "%s: %s" % (_label(item), reason)
    criteria = [c for c in carried if c[0].section == 1]
    if criteria:
        block = batched_block(artifact, art["sections"][1], items)
        if block is None:
            return False, "no Batched carried tests block"
        for item, _sha, excerpt in criteria:
            payload = _lines(excerpt)[-1][len(EVIDENCE[1][1]):]
            for path, name in split_tests(payload):
                if not passed(block, path, name):
                    return False, "%s: no passing line for %s" % (
                        _label(item), _show(path + b"::" + name))

    took = set(item.start for item, _sha, _excerpt in carried)
    counts = []
    for section in (1, 2):
        mine = [i for i in items if i.section == section]
        counts.append(sum(1 for i in mine if i.start in took))
        counts.append(sum(1 for i in mine if i.start in took or i.entry is not None))
    return True, tuple(counts)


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


def check(opts):
    """The check entry: (exit code, the one stdout line)."""
    delta = read_delta(_read(opts["delta"]))
    ctx = Context(delta.from_sha, delta.pin_sha,
                  nul_list(_read(opts["from-tree"]), "--from-tree"),
                  nul_list(_read(opts["pin-tree"]), "--pin-tree"),
                  delta.changes, delta.idir, os.fsencode(opts["prefix"]))
    ok, said = check_artifact(_read(opts["artifact"]), _read(opts["artifact-records"]),
                              _read(opts["report"]), _read(opts["records"]), ctx)
    if ok:
        return 0, b"delta carried %d/%d criteria, %d/%d findings\n" % said
    return 3, CTL.sub(b"?", said.encode("utf-8", "replace")) + b"\n"


def main(argv):
    try:
        if argv[:1] == ["list"]:
            code, out = 0, list_carriable(_options(argv[1:], LIST_OPTIONS))
        elif argv[:1] == ["check"]:
            code, out = check(_options(argv[1:], CHECK_OPTIONS))
        else:
            raise Usage()
        sys.stdout.buffer.write(out)
        sys.stdout.buffer.flush()
        return code
    except Usage:
        print(USAGE, file=sys.stderr)
        return 2
    except Exception as e:  # noqa: BLE001 - any failure is "could not list" or "could not check"
        print("preship-delta-check: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
