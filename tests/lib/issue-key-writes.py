#!/usr/bin/env python3
"""issue-key-writes.py <file>...: the per-issue state keys that shell files write (#1363).

Reads every call of state_ctx_set_many and state_issue_set_many and prints, one
record per line, tab-separated:

    key         <key>             <file>:<line>
    unreadable  <file>:<line>: <reason>
    calls       <N>

Exit 0, or 1 when an `unreadable` line was printed. tests/issue-key-coverage.bats
compares the keys with STATE_ISSUE_KEYS and _STATE_RESTORE_SPECS.

It fails closed. Each rule says what is accepted, and everything else is
unreadable, so a call shape nobody thought of is reported and not passed over:
  - a mention of a writer outside a comment line is a call at command position, the
    writer's definition, `declare -F <writer>`, or a message "<writer>: ...";
  - the arguments after <project> <issue> are <type key value> triplets, with a literal
    key or the variable of the `for` loop around it, whole "${array[@]}" arguments whose
    array this file assigns only as literal lists, or "$@" in a function that begins with
    its one `shift` and whose callers are in the same file.

Limits. It does not see:
  - a state write that bypasses the two functions: state_set, state_set_many,
    state_set_int, or _toml.py run directly;
  - a change to an array, or a call of a forwarding function, made in another file;
  - a change to a loop's key variable made by a function that the loop calls;
  - tests/, and prose: the caller chooses the files.
"""
import re
import sys
from pathlib import PurePath

WRITERS = ("state_ctx_set_many", "state_issue_set_many")
NAME = r"[A-Za-z_][A-Za-z0-9_]*"
KEY = re.compile(r"[a-z][a-z0-9_]*")
ARRAY = re.compile(r'"\$\{(' + NAME + r')\[@\]\}"')
FUNC = re.compile(r"^([ \t]*)(?:function[ \t]+)?(" + NAME + r")[ \t]*\(\)[ \t]*\{", re.M)
COMMAND = re.compile(
    r"(?:^|;|&&|\|\||(?<![=$])\(|(?<!\$)\{|!|\b(?:then|do|else|if|elif|while|until))[ \t]*$"
    r"|^[ \t]*[^\s()=]+\)[ \t]*$")  # the last form is a case arm


class Unreadable(Exception):
    pass


class Word(str):
    """A raw shell word; `splits` when an unquoted part of it can expand to several words."""
    splits = False


def _balanced(text, i, op, cl):
    """The index after the bracket that closes text[i], which opens a $(...) or a ${...}."""
    first, depth = i, 0
    while i < len(text):
        c = text[i]
        if c == "`" or (op == "(" and text.startswith("$'", i)):
            raise Unreadable("a backtick or a $'...' string")
        if c == '"' or (c == "'" and op == "("):
            i = _quoted(text, i)
            continue
        if text.startswith(("${", "$("), i):
            i = _expansion(text, i)
            continue
        if c == "\\":
            i += 1
        elif c == op:
            depth += 1
        elif c == cl:
            depth -= 1
            if depth == 0:
                if op == "(" and re.search(r"\bcase\b|<<|\s#", text[first:i]):
                    raise Unreadable("a case, a comment or a here-document inside a $(...)")
                return i + 1
        i += 1
    raise Unreadable(f"a {op} is never closed")


def _quoted(text, i):
    """The index after the quoted string that starts at text[i]."""
    if text[i] == "'":
        end = text.find("'", i + 1)
        if end >= 0:
            return end + 1
    else:
        j = i + 1
        while j < len(text):
            if text[j] == '"':
                return j + 1
            if text[j] == "`":
                raise Unreadable("a backtick or a $'...' string")
            if text[j] == "\\":
                j += 2
            elif text.startswith(("${", "$("), j):
                j = _expansion(text, j)
            else:
                j += 1
    raise Unreadable("a quote is never closed")


def _expansion(text, i):
    """The index after the $(...) or ${...} that starts at text[i]."""
    return _balanced(text, i + 1, *("()" if text[i + 1] == "(" else "{}"))


def _word(text, i):
    """The shell word that starts at text[i], and the index after it."""
    start, splits = i, False
    while i < len(text) and text[i] not in " \t\n;&|)" and not text.startswith("\\\n", i):
        c = text[i]
        if c in "<>(":
            raise Unreadable("a redirection or a subshell among the arguments")
        if c == "`" or text.startswith("$'", i):
            raise Unreadable("a backtick or a $'...' string")
        if c in "'\"":
            i = _quoted(text, i)
        elif text.startswith(("${", "$("), i):
            splits, i = True, _expansion(text, i)
        else:
            splits = splits or c in "$*?[{~"
            i += 2 if c == "\\" else 1
    word = Word(text[start:i])
    word.splits = splits
    return word, i


def words(text, i, in_list):
    """The shell words from text[i] to the end of the command, or to the `)` of a list."""
    out = []
    while i < len(text):
        c = text[i]
        if text.startswith("\\\n", i):
            i += 2
        elif c in " \t" or (c == "\n" and in_list):
            i += 1
        elif c == "#":
            end = text.find("\n", i)
            i = len(text) if end < 0 else end
        elif c in ";&|\n)":
            if in_list and c != ")":
                raise Unreadable("an operator inside a list")
            return out
        else:
            word, i = _word(text, i)
            out.append(word)
    if in_list:
        raise Unreadable("a list is never closed")
    return out


def one_word(what, word):
    """Refuse a word that can expand to several, or to none: the words after it would move."""
    if word.splits or re.search(r"\[[@*]\]|\$[@*]|\$\{[@*]", word):
        raise Unreadable(f"the {what} {word} can be more than one word")


class File:
    def __init__(self, path, world):
        self.path, self.world = path, world
        with open(path, encoding="utf-8", errors="surrogateescape", newline="") as fh:
            raw = fh.read().replace("\r\n", "\n")
        # A comment line is blanked and not dropped, so line numbers hold.
        self.text = re.sub(r"^[ \t]*#.*$", "", raw, flags=re.M)

    def where(self, pos):
        return f"{self.path}:{self.text.count(chr(10), 0, pos) + 1}"

    def block_end(self, pos, indent, closer):
        """The end of a block opened before pos: `closer` on the same line, else at its indent."""
        eol = self.text.find("\n", pos)
        eol = len(self.text) if eol < 0 else eol
        same = re.search(r"(?:^|;)[ \t]*" + closer + r"(?![\w])", self.text[pos:eol])
        if same:
            return pos + same.end()
        later = re.compile("^" + indent + closer + r"(?![\w])", re.M).search(self.text, eol)
        return later.end() if later else pos

    def function_at(self, pos):
        """(name, body start) of the innermost function around pos, or None."""
        best = None
        for m in FUNC.finditer(self.text, 0, pos):
            if pos < self.block_end(m.end(), m[1], r"\}"):
                best = (m[2], m.end())
        return best

    def mentions(self, name):
        """(position, words or Unreadable) of every use of a function that is not a call-free form."""
        for m in re.finditer(r"(?<![\w-])" + name + r"(?![\w-])", self.text):
            before = self.text[self.text.rfind("\n", 0, m.start()) + 1:m.start()]
            after = self.text[m.end():m.end() + 2]
            if (after == "()" and not before.strip()) or re.search(r"\bdeclare -F $", before) \
                    or (before.endswith('"') and after == ": "):
                continue
            try:
                if not COMMAND.search(before) or after[:1] not in (" ", "\t"):
                    raise Unreadable(f"{name} is not used as a plain command")
                yield m.start(), words(self.text, m.end(), False)
            except Unreadable as err:
                yield m.start(), err

    def lists(self, name):
        """(position, words) of each literal list assigned to an array of this file."""
        got = []
        whole = r"(?:^|(?<=[\s;(&|\"'=,]))" + name + r"(?=$|[\s;)&|\"',=+\[])"
        for m in re.finditer(whole, self.text, re.M):
            before = self.text[self.text.rfind("\n", 0, m.start()) + 1:m.start()]
            assign = re.compile(r"\+?=\(").match(self.text, m.end())
            declared = re.search(r"(?:^|;)[ \t]*(?:local|declare)(?: -a)?(?: [\w=\"$]+)* $", before)
            if assign and (declared or COMMAND.search(before)):
                got.append((m.start(), words(self.text, assign.end(), True)))
            elif not (declared and re.compile(r"[ \t]*(?:;|$)", re.M).match(self.text, m.end())):
                raise Unreadable(f"array {name} is used at {self.where(m.start())} other than as a literal list")
        for m in re.finditer(r"\$\{?[#!]?" + name + r"(?!\w)", self.text):
            if not re.compile(r"\$\{#?" + name + r"\[@\]\}").match(self.text, m.start()):
                raise Unreadable(f"array {name} is expanded at {self.where(m.start())} other than as a whole")
        return got

    def keys(self, args, pos, seen=()):
        """The keys of a <type key value>... stream found at pos."""
        i = 0
        while i < len(args):
            whole = ARRAY.fullmatch(args[i])
            if whole:
                if whole[1] in seen:
                    raise Unreadable(f"array {whole[1]} holds itself")
                found = self.lists(whole[1])
                if not found:
                    raise Unreadable(f"array {whole[1]} is not assigned in this file")
                for at, items in found:
                    yield from self.keys(items, at, seen + (whole[1],))
                i += 1
                continue
            if args[i] == '"$@"':
                yield from self.forwarded(pos)
                i += 1
                continue
            if args[i] not in ("str", "int", "bool"):
                raise Unreadable(f"expected str, int or bool, got {args[i]}")
            if len(args) < i + 3:
                raise Unreadable("the last triplet is short")
            key, value = args[i + 1], args[i + 2]
            one_word("value", value)
            if KEY.fullmatch(key):
                yield key
            else:
                yield from self.loop_keys(key, pos)
            i += 3

    def loop_keys(self, word, pos):
        var = re.fullmatch(r'"\$(?:(' + NAME + r')|\{(' + NAME + r')\})"', word)
        if not var:
            raise Unreadable(f"the key {word} is not a literal")
        name, around = var[1] or var[2], None
        for m in re.finditer(r"^([ \t]*)for " + name + r" in ([^;\n]+); do(?!\w)", self.text, re.M):
            end = self.block_end(m.end(), m[1], "done")
            if m.end() <= pos < end:
                around, body = m, self.text[m.end():end]
        if not around:
            raise Unreadable(f"the key {word} is not the variable of a loop around it")
        if re.search(r"(?<![\w$])(?<!\$\{)" + name + r"(?!\w)", body):
            raise Unreadable(f"the loop over {word} can change it")
        for item in words(around[2], 0, False):
            whole = ARRAY.fullmatch(item)
            items = [item]
            if whole:
                assigns = re.compile(r"(?<![\w$])" + whole[1] + r"\+?=")
                items = [k for f in self.world if assigns.search(f.text)
                         for _, found in f.lists(whole[1]) for k in found]
                if not items:
                    raise Unreadable(f"no given file assigns the list {whole[1]}")
            for key in items:
                if not KEY.fullmatch(key):
                    raise Unreadable(f"{key} in the loop over {word} is not a literal key")
                yield key

    def forwarded(self, pos):
        func = self.function_at(pos)
        if not func:
            raise Unreadable('"$@" outside a function')
        name, start = func
        if name in WRITERS:
            return  # the wrapper: its own callers are read
        if "lib" in PurePath(self.path).parent.parts:
            raise Unreadable(f'{name} forwards "$@" from a library, so its callers can be in any file')
        head = self.text[start:pos]
        first = re.match(r"\s*(?:[^\n]*;)?[ \t]*shift(?: (\d+))?[ \t]*(?:;|$)", head, re.M)
        if not first or len(re.findall(r"\bshift\b", head)) != 1 \
                or re.search(r"\b(?:if|case|for|while|until|select)\b", first[0]):
            raise Unreadable(f'{name} forwards "$@" without exactly one shift, on its first line')
        if re.search(r"(?<![\w-])set(?![\w-])", head):
            raise Unreadable(f'{name} runs set before it forwards "$@"')
        called = False
        for at, args in self.mentions(name):
            called = True
            if isinstance(args, Unreadable):
                raise Unreadable(f"{args} at {self.where(at)}")
            shifted = int(first[1] or 1)
            for word in args[:shifted]:
                one_word("leading argument", word)
            yield from self.keys(args[shifted:], at)
        if not called:
            raise Unreadable(f"{name} is never called in this file")


def main(paths):
    sys.stdout.reconfigure(newline="\n", errors="surrogateescape")
    world = []
    world.extend(File(p, world) for p in paths)
    bad = calls = 0
    for f in world:
        for writer in WRITERS:
            for pos, args in f.mentions(writer):
                calls += 1
                try:
                    if isinstance(args, Unreadable):
                        raise args
                    if args != ['"$@"']:
                        if len(args) < 3:
                            raise Unreadable("no triplet after <project> <issue>")
                        for word in args[:2]:
                            one_word("leading argument", word)
                        args = args[2:]
                    for key in f.keys(args, pos):
                        print(f"key\t{key}\t{f.where(pos)}")
                except Unreadable as err:
                    print(f"unreadable\t{f.where(pos)}: {err}")
                    bad += 1
    print(f"calls\t{calls}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
