#!/usr/bin/env python3
"""Line bins for a plan's size report (#937; spec §13.7).

Every changed path falls in one of four bins: production (source, scripts,
executable prompt logic), tests (tests, fixtures, harnesses), docs (README,
spec, notes, prose) or other (generated files, sample data, lock files). The
first matching rule wins: the project's override `<devdoc>/size-bins.toml`
in file order, then DEFAULT_RULES, then production.

Override file: exactly one top-level key, `bins`, an array of at most 500
`[pattern, bin]` string pairs (`bins = []` is valid). A pattern is non-empty,
at most 200 characters, not absolute, with no control character. Anything
else is malformed, and a malformed override is refused, never replaced by the
defaults. Patterns: `**/` any directories, `**` anything, `*` any run without
`/`, `?` one character but `/`. A pattern with a `/` fullmatches the whole
path; one without matches the last component. A leading `./` is stripped.

API: `load_rules(devdoc)`, `load_override(devdoc)`, `rules_from(override)`, `classify(path, rules)`, `total(listing, rules)`,
`glob_regex(pattern)`; `Malformed`, `ListingError`.
CLI (scripts/size-bins.sh resolves the devdoc and passes `--devdoc`):
  size-bins.py classify --devdoc <dir> <path>...   `<bin>\\t<path>\\t<rule>` per path
  size-bins.py total --devdoc <dir> <listing>      `prod: <a>, tests: <b>, docs: <c>, other: <d>`
  size-bins.py check --devdoc <dir>                silent when absent, else
                                                   `size-bins.toml ok: <n> entries`
Exit 0 ok; 1 the devdoc is not a directory; 2 usage or a bad listing (its line
number named); 3 a malformed override (check prints the line on stdout,
classify and total on stderr); 4 internal error. Stdlib only, Python 3.8.
"""
from __future__ import annotations

import argparse
import importlib.util
import os
import re
import sys
import unicodedata
from pathlib import Path

OVERRIDE_NAME = "size-bins.toml"
BINS = ("production", "tests", "docs", "other")
MAX_ENTRIES = 500
MAX_PATTERN = 200
NAME_CUT = 40
DEFAULT_RULES = (
    ("tests/**", "tests"), ("test/**", "tests"), ("test_*", "tests"),
    ("*_test.*", "tests"), ("*.test.*", "tests"), ("*.spec.*", "tests"),
    ("*.bats", "tests"),
    ("docs/**", "docs"), ("*.md", "docs"),
    ("*.lock", "other"), ("package-lock.json", "other"), ("pnpm-lock.yaml", "other"),
    ("go.sum", "other"), ("*.min.js", "other"), ("*.min.css", "other"),
)
FALLBACK = ("production", "fallback")
LISTING_LINE_RE = re.compile(r"(?P<value>[^ \t]+)[ \t]+(?P<path>.*[^ \t])[ \t]*")


def _load(name: str, filename: str):
    path = Path(__file__).resolve().parent / filename
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


try:
    _toml = _load("_size_bins_toml", "_toml.py")
    _LOAD_ERROR: BaseException | None = None
except BaseException as exc:  # reported as exit 4 by main(); a library import raises
    if __name__ != "__main__":
        raise
    _toml = None
    _LOAD_ERROR = exc


class Malformed(Exception):
    """The override file is malformed; `detail` is the message's last part."""
    def __init__(self, path, detail: str):
        super().__init__(f"size-bins.toml is malformed: {path}: {detail}")
        self.detail = detail


class ListingError(Exception):
    """A listing line that is not `<N|N-M> <path>` with a repo-relative path."""
    def __init__(self, lineno: int, text: str, why: str = "is not `<N|N-M> <path>`"):
        super().__init__(f"listing line {lineno} {why}: {text}")
        self.lineno = lineno


def _shown(value) -> str:
    """A name for a message: cut at NAME_CUT characters, control characters as `?`."""
    text = str(value)[:NAME_CUT]
    return "".join("?" if unicodedata.category(ch) == "Cc" else ch for ch in text)


def _bad_pattern(pattern: str) -> bool:
    return (not pattern or len(pattern) > MAX_PATTERN or pattern.startswith("/")
            or any(unicodedata.category(ch) == "Cc" for ch in pattern))


def glob_regex(pattern: str):
    """The compiled regex for one glob pattern (see the module docstring)."""
    out, i = [], 0
    while i < len(pattern):
        if pattern.startswith("**/", i):
            out.append("(?:[^/]*/)*")
            i += 3
        elif pattern.startswith("**", i):
            out.append(".*")
            i += 2
        elif pattern[i] == "*":
            out.append("[^/]*")
            i += 1
        elif pattern[i] == "?":
            out.append("[^/]")
            i += 1
        else:
            out.append(re.escape(pattern[i]))
            i += 1
    return re.compile("".join(out), re.S)


def _validate(path, data) -> list:
    if "bins" not in data:
        raise Malformed(path, "bins is missing")
    for key in data:
        if key != "bins":
            raise Malformed(path, f"unknown key '{_shown(key)}'")
    bins = data["bins"]
    if not isinstance(bins, list):
        raise Malformed(path, "bins is not an array")
    if len(bins) > MAX_ENTRIES:
        raise Malformed(path, f"more than {MAX_ENTRIES} entries")
    rules = []
    for i, entry in enumerate(bins):
        if not (isinstance(entry, list) and len(entry) == 2
                and all(isinstance(x, str) for x in entry)):
            raise Malformed(path, f"bins[{i}] is not a [pattern, bin] pair")
        pattern, kind = entry
        if kind not in BINS:
            raise Malformed(path, f"bins[{i}]: bin '{_shown(kind)}' is not "
                                  "production, tests, docs or other")
        if _bad_pattern(pattern):
            raise Malformed(path, f"bins[{i}]: pattern is empty, over {MAX_PATTERN} "
                                  "characters, absolute or has a control character")
        rules.append((pattern, kind, f"override:{i}"))
    return rules


def load_override(devdoc):
    """The override's rules, [] for `bins = []`, None when there is no file.
    Raises Malformed, also for a path that exists but cannot be read (a
    dangling symlink, a directory): never a silent fall back to the defaults."""
    path = Path(devdoc) / OVERRIDE_NAME
    if not os.path.lexists(path):
        return None
    try:
        data = _toml._load(path, retry=True)
    except OSError as e:
        raise Malformed(path, f"cannot be read: {e.strerror or type(e).__name__}") from None
    except (_toml.tomllib.TOMLDecodeError, UnicodeDecodeError, RecursionError) as e:
        first = (str(e).splitlines() or [type(e).__name__])[0]
        raise Malformed(path, f"not valid TOML: {first}") from None
    return _validate(path, data)


def rules_from(override) -> list:
    """(regex, bin, rule name, has-slash) for the override's rules, then the defaults."""
    override = override or []
    defaults = [(p, kind, f"default:{p}") for p, kind in DEFAULT_RULES]
    return [(glob_regex(p), kind, name, "/" in p) for p, kind, name in override + defaults]


def load_rules(devdoc) -> list:
    """`rules_from` the devdoc's override (read once). Raises Malformed."""
    return rules_from(load_override(devdoc))


def _normal(path: str) -> str:
    while path.startswith("./"):
        path = path[2:]
    return path


def classify(path: str, rules) -> tuple:
    """(bin, rule) for one path: `override:<i>`, `default:<pattern>` or `fallback`."""
    whole = _normal(path)
    last = whole.rsplit("/", 1)[-1]
    for regex, kind, name, slash in rules:
        if regex.fullmatch(whole if slash else last):
            return kind, name
    return FALLBACK


def _range(lo: int, hi: int) -> str:
    return str(lo) if lo == hi else f"{lo}-{hi}"


def total(listing: str, rules) -> str:
    """The four bins' totals for a `<N|N-M> <path>` listing, in the scope
    line's form. Blank lines and lines starting `#` are skipped."""
    # Loaded here, not at import: only `total` needs it, and `check` runs on
    # every doctor pass.
    plan_estimate = _load("_size_bins_plan_estimate", "plan-estimate.py")
    keys = dict(zip(BINS, plan_estimate.BIN_KEYS))
    sums = {kind: [0, 0] for kind in BINS}
    for lineno, line in enumerate(listing.split("\n"), 1):
        line = line[:-1] if line.endswith("\r") else line
        if not line.strip() or line.startswith("#"):
            continue
        m = LISTING_LINE_RE.fullmatch(line)
        value = plan_estimate.classify_lines(m.group("value")) if m else None
        if value is None or value["class"] != "lines":
            raise ListingError(lineno, _shown(line))
        # An absolute path misses every rule with a `/` in it, the whole
        # devagent override included, and would class silently wrong.
        if m.group("path").startswith("/"):
            raise ListingError(lineno, _shown(line),
                               "has an absolute path; write it relative to the repo root")
        kind, _rule = classify(m.group("path"), rules)
        sums[kind][0] += value["low"]
        sums[kind][1] += value["high"]
    return ", ".join(f"{keys[k]}: {_range(*sums[k])}" for k in BINS)


def _out(text: str, stream) -> None:
    stream.reconfigure(encoding="utf-8", newline="\n")
    stream.write(text + "\n")
    stream.flush()


def _parse_args(argv):
    ap = argparse.ArgumentParser(prog="size-bins",
                                 description="Class paths into the four line bins.")
    ap.add_argument("mode", choices=("classify", "total", "check"))
    ap.add_argument("--devdoc", required=True, help="the project's devdoc directory")
    ap.add_argument("args", nargs="*")
    # Python before 3.13 fills a nargs="*" positional that follows an option
    # (`classify --devdoc d a.py`) only through parse_intermixed_args, and
    # refuses the `--` the wrapper puts before the paths: split that off here.
    argv = list(sys.argv[1:] if argv is None else argv)
    tail = []
    if "--" in argv:
        cut = argv.index("--")
        argv, tail = argv[:cut], argv[cut + 1:]
    args = ap.parse_intermixed_args(argv)
    args.args = list(args.args) + tail
    want = {"classify": "one or more paths", "total": "one listing file", "check": "nothing"}
    n = len(args.args)
    if (args.mode == "classify" and n == 0) or (args.mode == "total" and n != 1) or (
            args.mode == "check" and n != 0):
        ap.error(f"{args.mode} takes {want[args.mode]}")
    return args


def main(argv=None) -> int:
    try:
        if _LOAD_ERROR is not None:
            raise _LOAD_ERROR
        args = _parse_args(argv)
        if not os.path.isdir(args.devdoc):
            sys.stderr.write(f"size-bins: the devdoc {args.devdoc} is not a directory\n")
            return 1
        try:
            override = load_override(args.devdoc)
        except Malformed as e:
            _out(str(e), sys.stdout if args.mode == "check" else sys.stderr)
            return 3
        if args.mode == "check":
            if override is not None:
                _out(f"size-bins.toml ok: {len(override)} entries", sys.stdout)
            return 0
        rules = rules_from(override)
        if args.mode == "classify":
            lines = []
            for p in args.args:
                kind, rule = classify(p, rules)
                lines.append(f"{kind}\t{p}\t{rule}")
            _out("\n".join(lines), sys.stdout)
            return 0
        try:
            with open(args.args[0], encoding="utf-8", newline="") as fh:
                listing = fh.read()
        except (OSError, UnicodeDecodeError) as e:
            sys.stderr.write(f"size-bins: cannot read the listing {args.args[0]}: {e}\n")
            return 2
        try:
            text = total(listing, rules)
        except ListingError as e:
            sys.stderr.write(f"size-bins: {e}\n")
            return 2
        _out(text, sys.stdout)
        return 0
    except SystemExit:
        raise
    except BaseException as e:  # never let a crash read as a clean answer
        sys.stderr.write(f"size-bins: internal error: {type(e).__name__}: {e}\n")
        return 4


if __name__ == "__main__":
    sys.exit(main())
