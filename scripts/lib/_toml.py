#!/usr/bin/env python3
"""Minimal TOML CLI shim used by devAgent bash libraries.

Reads via Python 3.11+ stdlib tomllib. Writes by emitting a conservative
subset of TOML by hand — we only need: top-level tables, nested tables,
string/bool/int scalars. Lists/dates/inline-tables are read-only.

Mutation verbs (set [--print-old], set-bool, set-int, unset, set-many,
set-if, transact) acquire an exclusive lock on a sibling .lock file for the
entire read-modify-write cycle and write via tempfile + atomic os.rename.
Concurrent writers are serialized. The lock uses fcntl.flock on POSIX
and falls back to msvcrt.locking on Windows (where fcntl does not
exist); read-only verbs never touch the lock, so a missing fcntl must
not break them (that was #288).

On POSIX, readers do not need to lock: rename atomicity guarantees a
consistent view. That guarantee is weaker on Windows — a concurrent
reader holding the file open can make a writer's os.replace (or the
reader's own open) raise a transient sharing violation. On Windows the
racing sites bounded-retry that transient error via _retry_windows_share
(#293); on POSIX the helper is a passthrough (the retry machinery is
unreachable — the only POSIX-visible delta is _dump cleaning up an orphan
.tmp if a replace ever fails).
"""

from __future__ import annotations
import datetime
import os
import stat
import time
try:
    import fcntl
except ImportError:   # Windows / any interpreter without fcntl
    fcntl = None      # _locked_rmw falls back to msvcrt (imported there,
                      # so read-only verbs never depend on either module)
import sys
try:
    import tomllib          # stdlib, Python >= 3.11
except ModuleNotFoundError:  # Python 3.8-3.10: the same parser, packaged
    import tomli as tomllib  # apt install python3-tomli / pip install tomli
from contextlib import contextmanager
from pathlib import Path

# A record field holding one of these cannot be framed on one TAB-separated line.
_UNFRAMEABLE = ("\t", "\r", "\n", "\x00")

_RETRY_ATTEMPTS = 10


def _retry_windows_share(fn, *, also_missing=False):
    """Run fn(), retrying a transient Windows sharing violation.

    POSIX-invariant: on non-Windows, call fn() exactly once — the
    replace-under-open / read-during-replace races this guards do not
    occur there, and retrying a genuine ENOENT/EACCES would only add
    latency to the common absent/unreadable path. On Windows, a
    concurrent unlocked reader vs the atomic replace surfaces as
    PermissionError (CPython maps the SHARING_VIOLATION/ACCESS_DENIED
    winerrors to EACCES → PermissionError; no winerror inspection
    needed). Bounded retry with escalating backoff, then fail loud —
    never silently drop a write. `also_missing` additionally retries
    FileNotFoundError; use it ONLY where existence is already
    established (a later miss is then a genuine mid-replace transient).
    """
    if os.name != "nt":
        return fn()
    exc = (PermissionError, FileNotFoundError) if also_missing else (PermissionError,)
    delay = 0.001
    for attempt in range(_RETRY_ATTEMPTS):
        try:
            return fn()
        except exc:
            if attempt == _RETRY_ATTEMPTS - 1:
                raise
            time.sleep(delay)
            delay = min(delay * 2, 0.05)


def _load(path: Path, retry: bool = False) -> dict:
    # retry=True only for the LOCK-FREE readers (get/validate/list-*): a
    # transient sharing violation from a concurrent writer's replace is
    # worth retrying there. Under _locked_rmw (retry=False) writers are
    # serialized, so a miss is genuine and retrying would only stall the
    # queue. A TOMLDecodeError is not an OSError, so it never retries.
    def _open_and_load() -> dict:
        with path.open("rb") as fh:
            return tomllib.load(fh)
    return _retry_windows_share(_open_and_load) if retry else _open_and_load()


class _NoWrite(Exception):
    """Sentinel: escape _locked_rmw WITHOUT dumping (#96 — a compare-fail or
    rejected transaction must leave the file byte-identical; the clean-exit
    path always rewrites)."""
    def __init__(self, code: int, msg: str = ""):
        self.code = code
        self.msg = msg


@contextmanager
def _locked_rmw(path: Path):
    """Exclusive-locked read-modify-write.

    Usage:
        with _locked_rmw(path) as data:
            data["x"] = 1
        # _dump(path, data) happens automatically on clean exit;
        # lock is released even on exception.
    """
    lock_path = path.with_suffix(path.suffix + ".lock")
    lock_path.touch(exist_ok=True)
    # Open with "a" (never "w"): msvcrt byte-range locks are mandatory, and a
    # truncating open of a .lock another process holds can fail. "a" never
    # truncates and is equivalent for advisory flock. Content is never used.
    with lock_path.open("a") as lock:
        if fcntl:
            fcntl.flock(lock, fcntl.LOCK_EX)
        else:
            import errno
            import msvcrt
            # msvcrt.locking(LK_LOCK) waits ~10×1s then raises OSError with
            # errno EDEADLOCK when the region is held elsewhere; flock(LOCK_EX)
            # instead blocks indefinitely. Retry ONLY that contention error to
            # match flock semantics (each attempt blocks internally, so this is
            # not a busy-spin); any other OSError (bad fd, invalid arg) is a
            # real failure and must propagate rather than spin. Lock 1 byte
            # at a fixed offset (0).
            lock.seek(0)
            while True:
                try:
                    msvcrt.locking(lock.fileno(), msvcrt.LK_LOCK, 1)
                    break
                except OSError as e:
                    if e.errno != errno.EDEADLOCK:
                        raise
        try:
            data = _load(path)
            yield data
            _dump(path, data)
        finally:
            if fcntl:
                fcntl.flock(lock, fcntl.LOCK_UN)
            else:
                # Best-effort unlock: the OS drops the lock at handle close
                # regardless, so a raising seek/LK_UNLCK here must never mask
                # an exception propagating from the with-block body.
                try:
                    lock.seek(0)
                    msvcrt.locking(lock.fileno(), msvcrt.LK_UNLCK, 1)
                except OSError:
                    pass


def _walk(data: dict, dotted: str):
    cur = data
    for part in dotted.split("."):
        if not isinstance(cur, dict) or part not in cur:
            raise KeyError(dotted)
        cur = cur[part]
    return cur


def _emit_str(s: str) -> str:
    # #99: escape \ " and control chars so a value containing a newline (or any
    # control char) can't produce invalid TOML that bricks every later load.
    out = []
    for c in s:
        o = ord(c)
        if c == "\\":
            out.append("\\\\")
        elif c == '"':
            out.append('\\"')
        elif c == "\n":
            out.append("\\n")
        elif c == "\t":
            out.append("\\t")
        elif c == "\r":
            out.append("\\r")
        elif o < 0x20 or o == 0x7F:
            out.append(f"\\u{o:04X}")
        else:
            out.append(c)
    return '"' + "".join(out) + '"'


def _emit_value(v) -> str:
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, str):
        return _emit_str(v)
    # #99: emit the remaining legal-to-read types so mutating a file that already
    # contains them does not die with a raw TypeError mid-rewrite.
    if isinstance(v, float):
        return repr(v)
    if isinstance(v, (datetime.datetime, datetime.date, datetime.time)):
        return v.isoformat()
    if isinstance(v, list):
        return "[" + ", ".join(_emit_value(x) for x in v) + "]"
    raise TypeError(f"cannot emit type {type(v).__name__}")


def _get_text(data: dict, dotted: str):
    """`get`'s lookup of <dotted>: the text it prints (a string verbatim, any other
    type as its TOML literal), or None when the value is a table. Raises KeyError
    when <dotted> is absent, and TypeError for a value _emit_value cannot emit (an
    array holding an inline table), which `get` lets escape (rc 1). #664: `get`
    and `get-each` both look up through this, so the two cannot drift."""
    v = _walk(data, dotted)
    if isinstance(v, dict):
        return None
    return v if isinstance(v, str) else _emit_value(v)


def _rec_escape(s: str) -> str:
    """#1199: the E record's field for a value holding CR or LF. `\\` doubles;
    LF, CR and TAB become \\n \\r \\t; every other C0 byte and DEL become
    \\xHH (two lowercase hex digits); everything else is verbatim (UTF-8).
    The bash readers decode it with `printf -v <var> '%b'` only (never eval,
    source or echo -e). A value holding NUL is never escaped: %b would end it
    at the NUL, so callers refuse or defer it instead."""
    out = []
    for c in s:
        o = ord(c)
        if c == "\\":
            out.append("\\\\")
        elif c == "\n":
            out.append("\\n")
        elif c == "\r":
            out.append("\\r")
        elif c == "\t":
            out.append("\\t")
        elif o < 0x20 or o == 0x7F:
            out.append(f"\\x{o:02x}")
        else:
            out.append(c)
    return "".join(out)


def _value_rec(label: str, text: str | None):
    """#1199: get-each's/get-many's record for one lookup: `1` for a table or
    an absent/unprintable value (text None), `E` (escaped) for a text holding
    CR or LF, else `0` with the text verbatim. None when the text holds CR or
    LF and NUL: it cannot be escaped (see _rec_escape)."""
    if text is None:
        return f"1\t{label}\t"
    if "\r" in text or "\n" in text:
        if "\x00" in text:
            return None
        return f"E\t{label}\t{_rec_escape(text)}"
    return f"0\t{label}\t{text}"


def _emit_table(name: str, table: dict, out: list[str]) -> None:
    if name:
        out.append(f"[{name}]")
    scalars = []
    subtables = []
    for k, v in table.items():
        if isinstance(v, dict):
            subtables.append((k, v))
        else:
            scalars.append((k, v))
    for k, v in scalars:
        out.append(f"{k} = {_emit_value(v)}")
    if name or scalars:
        out.append("")
    for k, sub in subtables:
        _emit_table(f"{name}.{k}" if name else k, sub, out)


def _dump(path: Path, data: dict) -> None:
    out: list[str] = []
    _emit_table("", data, out)
    text = "\n".join(out).rstrip() + "\n"
    tmp = path.with_suffix(path.suffix + ".tmp")
    # #294: newline="" (LF, not Windows CRLF) + explicit UTF-8 to match the
    # tomllib binary read — else a non-ASCII value writes cp1252 and the next
    # read raises TOMLDecodeError (a bricked state file).
    tmp.write_text(text, newline="", encoding="utf-8")
    # #315: tmp.write_text created tmp at 0666 & ~umask; the replace below would
    # carry that onto path, discarding the 0600 state_init sets. Preserve the
    # destination's mode (or 0600 on a fresh create) so doctor's 600 check holds.
    try:
        _mode = stat.S_IMODE(path.stat().st_mode)
    except FileNotFoundError:
        _mode = 0o600
    tmp.chmod(_mode)
    # PermissionError only: a concurrent unlocked reader holding `path` open
    # makes the replace fail transiently on Windows — retry. A
    # FileNotFoundError here would mean `tmp` itself vanished (unrecoverable),
    # so it is NOT retried. Clean up the orphan tmp if we exhaust the retries.
    try:
        _retry_windows_share(lambda: tmp.replace(path))
    except OSError:
        try:
            tmp.unlink(missing_ok=True)   # best-effort: don't let a cleanup
        except OSError:                   # failure mask the real replace error
            pass
        raise


def _set_path(data: dict, dotted: str, value) -> None:
    parts = dotted.split(".")
    cur = data
    for p in parts[:-1]:
        cur = cur.setdefault(p, {})
        if not isinstance(cur, dict):
            raise ValueError(f"{p} is not a table")
    cur[parts[-1]] = value


def _unset_path(data: dict, dotted: str) -> None:
    parts = dotted.split(".")
    cur = data
    for p in parts[:-1]:
        if p not in cur or not isinstance(cur[p], dict):
            return
        cur = cur[p]
    cur.pop(parts[-1], None)


def _list_tables(data: dict, prefix: str = "") -> list[str]:
    out = []
    for k, v in data.items():
        if isinstance(v, dict):
            name = f"{prefix}.{k}" if prefix else k
            out.append(name)
            out.extend(_list_tables(v, name))
    return out


class _NotATable(Exception):
    """#963: the named table exists but its value is not a table."""


def _list_keys(data: dict, table: str | None) -> list[str]:
    # KeyError: the table is absent. _NotATable: it is present but is not a
    # table (`parked = true`), which a caller must not read as "no keys".
    cur = data if not table else _walk(data, table)
    if not isinstance(cur, dict):
        raise _NotATable(table or "")
    return [k for k, v in cur.items() if not isinstance(v, dict)]


def _coerce(typ: str, key: str, raw: str):
    """Coerce a typed CLI value (#96). Raises ValueError with a clean message
    (callers map it to exit 2) — shared by set-many and the set-int path so
    typing policy cannot diverge."""
    if typ == "str":
        return _parse_raw(raw)
    if typ == "int":
        try:
            return int(raw)
        except ValueError:
            raise ValueError(f"'{raw}' is not an int for key '{key}'")
    if typ == "bool":
        if raw not in ("true", "false"):
            raise ValueError(f"'{raw}' is not true|false for key '{key}'")
        return raw == "true"
    raise ValueError(f"unknown type '{typ}'")


def _parse_raw(raw: str):
    """Parse a raw CLI-supplied scalar.

    Quoted strings ('...' or "...") are stripped. Bare tokens are passed
    through as strings (callers should use set-bool/set-int for typed values).
    """
    if len(raw) >= 2 and raw[0] == raw[-1] and raw[0] in ('"', "'"):
        return raw[1:-1]
    return raw


def _has_comment(raw: str) -> bool:
    """True if the TOML text contains a real comment (a '#' outside a string).

    #100: mutation rewrites from the parsed tree and drops comments, so the
    mutation verbs refuse comment-bearing files. A '#' inside a "..."/'...'
    string value is not a comment.
    """
    for line in raw.splitlines():
        quote = None
        for ch in line:
            if quote:
                if ch == quote:
                    quote = None
            elif ch in ('"', "'"):
                quote = ch
            elif ch == '#':
                return True
    return False


def main(argv: list[str]) -> int:
    # #294: force UTF-8 + no newline translation on the console. Windows
    # text-mode stdout otherwise rewrites a value's `\n`→`\r\n` (corrupting
    # multiline output and leaving a trailing `\r` on single-line values for
    # every caller), and encodes in the locale code page (cp1252) rather than
    # the UTF-8 the tomllib read path assumes. Both streams, first thing, so
    # every `print()` below is covered; identity on POSIX. Guarded: a
    # replaced/detached stream (StringIO in in-process tests) is left alone.
    for _s in (sys.stdout, sys.stderr):
        try:
            # Preserve the stream's existing errors handler — reconfigure()
            # silently resets it to "strict" otherwise, which on POSIX would
            # flip stderr from backslashreplace to strict and make an error
            # message with an undecodable (surrogateescape'd) path raise
            # instead of printing. errors=_s.errors keeps this identity on
            # POSIX (encoding is already utf-8 there); only newline changes.
            _s.reconfigure(newline="", encoding="utf-8", errors=_s.errors)
        except (AttributeError, ValueError, OSError):
            pass
    if len(argv) < 2:
        print("usage: _toml.py <verb> <file> [args...]", file=sys.stderr)
        return 2
    # #96: `set --print-old <file> <key> <value>` — strip the flag before
    # positional parsing (it sits between verb and file).
    print_old = False
    if argv[0] == "set" and len(argv) >= 2 and argv[1] == "--print-old":
        print_old = True
        argv = [argv[0]] + argv[2:]
        if len(argv) < 2:
            print("usage: _toml.py set --print-old <file> <key> <value>", file=sys.stderr)
            return 2
    # #96: set-many --print-old <key> — emit that key's pre-write value from
    # inside the lock (the race-free clobber-warn input for transactions).
    sm_print_old = None
    if argv[0] == "set-many" and len(argv) >= 3 and argv[1] == "--print-old":
        sm_print_old = argv[2]
        argv = [argv[0]] + argv[3:]
        if len(argv) < 2:
            print("usage: _toml.py set-many --print-old <key> <file> <triplets...>", file=sys.stderr)
            return 2

    verb, file = argv[0], Path(argv[1])
    rest = argv[2:]

    if verb == "validate":
        try:
            _load(file, retry=True)
        except Exception as e:
            print(f"_toml: {e}", file=sys.stderr)
            return 1
        return 0

    if verb == "get":
        # #99: distinguish an unparseable file (exit 2) from a missing key
        # (exit 1) so state_get does not silently report "no active issue" on a
        # corrupted state file.
        try:
            data = _load(file, retry=True)
        except Exception as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2
        try:
            text = _get_text(data, rest[0])
        except KeyError:
            return 1
        if text is None:
            print(f"_toml: '{rest[0]}' is a table, not a value", file=sys.stderr)
            return 1
        print(text)
        return 0

    if verb == "get-list":
        # #611: an array-of-strings value, one element per line (a `get` prints
        # the TOML literal, which no shell caller should re-parse). rc 1 missing
        # key, rc 3 wrong type — distinct, so a caller can die on the latter.
        try:
            data = _load(file, retry=True)
        except Exception as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2
        try:
            v = _walk(data, rest[0])
        except KeyError:
            return 1
        if not isinstance(v, list) or not all(isinstance(x, str) for x in v):
            print(f"_toml: '{rest[0]}' is not an array of strings", file=sys.stderr)
            return 3
        # #654: one element per output line IS this verb's contract, so an element holding
        # a line break would read as two (measured: ["a\nb"] printed a and b, rc 0). A
        # consumer cannot tell, and for evidence_platforms two shorter entries are two
        # BROADER ones. Refused here, at the source, for every consumer (register Issue-82).
        if any(("\n" in x) or ("\r" in x) for x in v):
            print(f"_toml: '{rest[0]}' has an element containing a line break", file=sys.stderr)
            return 3
        for x in v:
            print(x)
        return 0

    if verb == "list-tables":
        # #963: an unparseable or missing file exits 2, as `get` does (#99).
        try:
            data = _load(file, retry=True)
        except Exception as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2
        for t in _list_tables(data):
            print(t)
        return 0

    if verb == "get-each":
        # #664: every <table>.<name>.<key> in ONE spawn, for the scope guard's
        # project enumeration (config_get_project_field_each in config.sh).
        #   get-each <file> <table> <key> [<key>...]
        # stdout, one record per (name, key), every record (the last included)
        # ending in LF. #1046: with several keys the records are name-major: for
        # each name in the order below, one record per <key> in argument order
        # (config_prime_each in config.sh). One <key> prints exactly what it did
        # before: one record per name.
        #   0<TAB><name><TAB><value>  `get <file> <table>.<name>.<key>` would exit 0;
        #                             <value> is exactly the text it prints (_get_text)
        #   E<TAB><name><TAB><esc>    #1199: the same, for a text holding CR or LF:
        #                             <esc> is it escaped by _rec_escape, which the
        #                             readers decode with printf %b
        #   1<TAB><name><TAB>         that `get` would exit 1: the key is absent, its
        #                             value is a table, or it is a value get cannot print
        # On rc 0 the names are exactly those config_list_projects yields for
        # <table> = project, in its order: list-tables' paths, kept where `awk -F. '$1==<table>
        # && NF==2'` keeps them, so an empty name and a name holding "." are skipped.
        # A quoted top-level ["project.x"] is such a path, so its phantom x is a 1
        # record (its `get` walks project -> x and misses). <key> is walked with
        # _walk, as get does, so a dotted key (paths.x) works.
        # rc 0  printed; no records when <table> is absent or not a table
        # rc 2  usage (fewer than 3 args), or <file> missing/unparseable (as get)
        # rc 3  any table path holds CR or LF (config_list_projects' line-based awk
        #       would split it into names no record matches: a dotted
        #       [project."a\nb.c"] or a top-level ["zz\nproject.x"]), a name holds
        #       TAB, or a value holds CR or LF together with NUL (no E record
        #       can carry it): nothing on stdout (the get-list #654 precedent: a
        #       record that cannot be framed on one line is refused at the source)
        if len(rest) < 2:
            print("usage: _toml.py get-each <file> <table> <key> [<key>...]", file=sys.stderr)
            return 2
        table, keys = rest[0], rest[1:]
        try:
            data = _load(file, retry=True)
        except Exception as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2
        prefix = table + "."
        records = []
        tables = _list_tables(data)
        for t in tables:
            if "\n" in t or "\r" in t:
                print(f"_toml: table path {t!r} cannot be printed on one line", file=sys.stderr)
                return 3
        for t in tables:
            if not t.startswith(prefix):
                continue
            name = t[len(prefix):]
            if not name or "." in name:
                continue
            for key in keys:
                try:
                    text = _get_text(data, f"{table}.{name}.{key}")
                except (KeyError, TypeError):
                    text = None
                rec = _value_rec(name, text)
                if rec is None or "\t" in name or "\r" in rec or "\n" in rec:
                    print(f"_toml: '{table}.{name}' cannot be printed on one line", file=sys.stderr)
                    return 3
                records.append(rec)
        for r in records:
            print(r)
        return 0

    if verb == "get-many":
        # #795: many `get` lookups in ONE parse, for template.sh list's config
        # reads (config_get_many in config.sh).
        #   get-many <file> <dotted>...
        # stdout, one record per <dotted>, in argument order, every record (the last
        # included) ending in LF:
        #   0<TAB><dotted><TAB><value>  `get <file> <dotted>` would exit 0; <value> is
        #                               exactly the text it prints (_get_text)
        #   E<TAB><dotted><TAB><esc>    #1199: the same, for a text holding CR or LF,
        #                               escaped by _rec_escape (decoded with printf %b)
        #   1<TAB><dotted><TAB>         `get` would exit 1: absent (a missing table
        #                               included), a table, or a value get cannot
        #                               print (_emit_value TypeError)
        # rc 0  printed: exactly one record per <dotted>
        # rc 2  usage (no <dotted>), or <file> missing/unparseable (as get); nothing
        #       on stdout
        # rc 3  a <dotted> holds TAB, CR or LF, or a value holds CR or LF together
        #       with NUL: nothing on stdout (the get-list #654 / get-each
        #       precedent: a record that cannot be framed on one line is refused
        #       at the source)
        # A TAB inside a 0 record's value is legal: the value is the last field.
        if not rest:
            print("usage: _toml.py get-many <file> <dotted>...", file=sys.stderr)
            return 2
        try:
            data = _load(file, retry=True)
        except Exception as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2
        records = []
        for dotted in rest:
            try:
                text = _get_text(data, dotted)
            except (KeyError, TypeError):
                text = None
            rec = _value_rec(dotted, text)
            if rec is None or "\t" in dotted or "\r" in rec or "\n" in rec:
                print(f"_toml: {dotted!r} cannot be printed on one line", file=sys.stderr)
                return 3
            records.append(rec)
        for r in records:
            print(r)
        return 0

    if verb == "dump":
        # #1199: every table path and every walkable key of <file> in ONE parse,
        # for the run-wide config prime (config_prime_all in config.sh).
        #   dump <file>
        # stdout, every record (the last included) ending in LF; the T records
        # first, then the value records in document order (depth first):
        #   T<TAB><path>               one per list-tables line, in its order
        #   0<TAB><dotted><TAB><text>  a walkable key whose `get` exits 0; <text>
        #                              is _get_text's, holding no CR, LF or NUL
        #   E<TAB><dotted><TAB><esc>   the same, <text> holding CR or LF (and no
        #                              NUL), escaped by _rec_escape
        #   R<TAB><dotted>             a walkable key to read per key: a table, a
        #                              value get cannot print, a value holding NUL
        # A walkable key is a path from the root whose every component holds no
        # "."; <dotted> joins the components with "." — exactly the strings _walk
        # resolves to that node. A key holding "." (and all below it) has no
        # record, as its `get` walks elsewhere; an absent key has none either.
        # rc 0  printed
        # rc 2  usage, or <file> missing/unparseable (get's stderr line); nothing
        #       on stdout
        # rc 3  a table path, or a walkable dotted key, holding TAB, CR, LF or
        #       NUL: nothing on stdout (a record that cannot be framed on one
        #       line is refused at the source, as get-each does)
        if rest:
            print("usage: _toml.py dump <file>", file=sys.stderr)
            return 2
        try:
            data = _load(file, retry=True)
        except Exception as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2
        records = []
        for t in _list_tables(data):
            if any(c in t for c in _UNFRAMEABLE):
                print(f"_toml: table path {t!r} cannot be printed on one line", file=sys.stderr)
                return 3
            records.append(f"T\t{t}")
        def _walkable(prefix, node):
            # (dotted, value) for each child whose key holds no ".", in order
            return [(k if prefix is None else f"{prefix}.{k}", v)
                    for k, v in node.items() if "." not in k]

        pending = _walkable(None, data)[::-1]   # a stack: depth first, in order
        while pending:
            dotted, v = pending.pop()
            if any(c in dotted for c in _UNFRAMEABLE):
                print(f"_toml: key {dotted!r} cannot be printed on one line", file=sys.stderr)
                return 3
            if isinstance(v, dict):
                records.append(f"R\t{dotted}")
                pending.extend(_walkable(dotted, v)[::-1])
                continue
            try:
                text = _get_text(data, dotted)
            except (KeyError, TypeError):
                text = None
            if text is None or "\x00" in text:
                records.append(f"R\t{dotted}")
            else:
                records.append(_value_rec(dotted, text))
        for r in records:
            print(r)
        return 0

    if verb == "list-keys":
        # #963: rc 2 an unparseable or missing file (as `get`, #99), rc 1 the
        # table is absent, rc 3 it is present but not a table (as get-list's
        # wrong type) — distinct, so a caller can fail closed on 2 and 3.
        try:
            data = _load(file, retry=True)
        except Exception as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2
        table = rest[0] if rest else None
        try:
            keys = _list_keys(data, table)
        except KeyError:
            return 1
        except _NotATable:
            print(f"_toml: '{table}' is not a table", file=sys.stderr)
            return 3
        for k in keys:
            print(k)
        return 0

    if verb == "list-keys-many":
        # #1046: many `list-keys` lookups, over one or more files, in ONE spawn
        # (config_prime_list_keys in config.sh; portfolio.sh's step_models and
        # state-file reads).
        #   list-keys-many <file> <table>... [--file <file> <table>...]...
        # stdout, one record per <table>, in argument order, every record (the
        # last included) ending in LF:
        #   0[<TAB><key>]...  `list-keys <file> <table>` would exit 0; its keys,
        #                     in its order
        #   1 | 2 | 3         list-keys' exit code for that file and table: 1 the
        #                     table is absent, 2 the file is missing or
        #                     unparseable, 3 it is not a table
        # "" as <table> is the file's top level, as for list-keys. Each file is
        # parsed once, through _load(retry=True) as list-keys loads it; a file
        # named in two groups is allowed. Nothing is printed on stderr for a
        # per-table code.
        # rc 0  printed: exactly one record per <table>
        # rc 2  usage (a group with no <table>, --file with no file, any other
        #       --token): nothing on stdout
        # rc 3  a listed key holds TAB, CR or LF: nothing on stdout (the get-each
        #       precedent: a record that cannot be framed on one line is refused)
        groups = [(argv[1], [])]
        i = 0
        while i < len(rest):
            tok = rest[i]
            if tok == "--file":
                if i + 1 >= len(rest):
                    print("usage: _toml.py list-keys-many <file> <table>... [--file <file> <table>...]...", file=sys.stderr)
                    return 2
                groups.append((rest[i + 1], []))
                i += 2
                continue
            if tok.startswith("--"):
                print(f"_toml: list-keys-many: unknown option '{tok}'", file=sys.stderr)
                return 2
            groups[-1][1].append(tok)
            i += 1
        if any(not tables for _, tables in groups):
            print("usage: _toml.py list-keys-many <file> <table>... [--file <file> <table>...]...", file=sys.stderr)
            return 2
        parsed: dict = {}
        records = []
        for path_s, tables in groups:
            if path_s not in parsed:
                try:
                    parsed[path_s] = _load(Path(path_s), retry=True)
                except Exception:
                    parsed[path_s] = None
            data = parsed[path_s]
            for t in tables:
                if data is None:
                    records.append("2")
                    continue
                try:
                    keys = _list_keys(data, t)
                except KeyError:
                    records.append("1")
                    continue
                except _NotATable:
                    records.append("3")
                    continue
                if any(("\t" in k) or ("\r" in k) or ("\n" in k) for k in keys):
                    print(f"_toml: a key of '{t}' in {path_s} cannot be printed on one line", file=sys.stderr)
                    return 3
                records.append("\t".join(["0"] + keys))
        for r in records:
            print(r)
        return 0

    if verb == "where-read":
        # #1279: the session-start hook's reads in ONE spawn (hooks/lib/rehydrate.sh).
        #   where-read <config> <project> <state>
        #   <state> is the state file's path, or - when the caller found no regular
        #   file there.
        # rc 0: exactly six lines, each ending in LF, fields TAB-separated, in this
        # order:
        #   project<TAB><project>                         argv's <project>, echoed
        #   devdoc<TAB>0<TAB><text> | devdoc<TAB>1        get project.<project>.devdoc_dir
        #   state<TAB>none | state<TAB>ok | state<TAB>bad none: <state> was -; bad:
        #                                                 get's rc 2 (missing/unparseable)
        #   active<TAB>0<TAB><text> | active<TAB>1        get active_issue (always 1
        #                                                 unless state ok)
        #   issue_dir<TAB>0<TAB><text> | issue_dir<TAB>1  get issue_dir (always 1 unless
        #                                                 state ok)
        #   parked[<TAB><key>]...                         list-keys parked: its keys in its
        #                                                 order when state ok and list-keys
        #                                                 would exit 0; else the bare word
        # <text> is _get_text's (a string verbatim, any other scalar its TOML
        # literal); a table, an absent key or a TypeError is 1. Both files load
        # through _load(retry=True), as get and list-keys do.
        # rc 4 (defer; nothing on stdout): <config> missing or unparseable; <project>
        #   empty, holding ".", or not a project.<name> path of _list_tables; any
        #   table path of <config> holding TAB, CR, LF or NUL; a printed <text>
        #   holding TAB, CR, LF or NUL; a parked key empty or holding TAB, CR, LF or
        #   NUL. (A reader splits each record at its first TAB, so no field may hold
        #   one; a record that cannot be framed is refused at the source.)
        # rc 2 (usage; nothing on stdout): not exactly three arguments.
        if len(rest) != 2:
            print("usage: _toml.py where-read <config> <project> <state>", file=sys.stderr)
            return 2
        project, state_arg = rest

        def _defer(why: str) -> int:
            print(f"_toml: where-read: {why}", file=sys.stderr)
            return 4

        try:
            cfg = _load(file, retry=True)
        except Exception as e:
            return _defer(f"{file}: {e}")
        tables = _list_tables(cfg)
        for t in tables:
            if any(c in t for c in _UNFRAMEABLE):
                return _defer(f"table path {t!r} cannot be printed on one line")
        if not project or "." in project or f"project.{project}" not in tables:
            return _defer(f"{project!r} is not a configured project")

        def _text_rec(label: str, data, dotted: str):
            # (record, None), or (None, why) for a text no record can frame
            try:
                text = _get_text(data, dotted)
            except (KeyError, TypeError):
                text = None
            if text is None:
                return f"{label}\t1", None
            if any(c in text for c in _UNFRAMEABLE):
                return None, f"'{dotted}' cannot be printed on one line"
            return f"{label}\t0\t{text}", None

        records = [f"project\t{project}"]
        rec, why = _text_rec("devdoc", cfg, f"project.{project}.devdoc_dir")
        if rec is None:
            return _defer(why)
        records.append(rec)
        state = None
        if state_arg == "-":
            records.append("state\tnone")
        else:
            try:
                state = _load(Path(state_arg), retry=True)
                records.append("state\tok")
            except Exception:
                records.append("state\tbad")
        if state is None:
            records += ["active\t1", "issue_dir\t1", "parked"]
        else:
            for label, dotted in (("active", "active_issue"), ("issue_dir", "issue_dir")):
                rec, why = _text_rec(label, state, dotted)
                if rec is None:
                    return _defer(why)
                records.append(rec)
            try:
                keys = _list_keys(state, "parked")
            except (KeyError, _NotATable):
                keys = []
            for k in keys:
                if not k or any(c in k for c in _UNFRAMEABLE):
                    return _defer(f"parked key {k!r} cannot be printed as a field")
            records.append("\t".join(["parked"] + keys))
        for r in records:
            print(r)
        return 0

    # #100: mutation rewrites the file from the parsed tree, dropping comments
    # and reformatting inline tables. Refuse a comment-bearing file (e.g. the
    # hand-commented config.toml) so a mis-pointed mutation can't destroy it.
    # Machine-written state files have no comments; new files don't exist yet.
    # Shared by ALL mutation verbs (#96 hoisted the duplicate).
    if verb in {"set", "set-bool", "set-int", "unset", "set-many", "set-if", "transact"}:
        # #293: this unlocked pre-lock read races a concurrent writer's replace
        # on Windows. Retry the transient sharing violation; also_missing=True
        # is safe because file.exists() just passed, so a later miss is a
        # genuine mid-replace transient (not a permanently-absent file).
        if file.exists() and _has_comment(
                _retry_windows_share(lambda: file.read_text(encoding="utf-8"), also_missing=True)):
            print(f"_toml: refusing to mutate comment-bearing file {file} "
                  "(mutation drops comments; it is for comment-free state files)",
                  file=sys.stderr)
            return 1

    if verb in {"set", "set-bool", "set-int", "unset"}:
        # #96: print_old (set --print-old) emits the pre-write value from
        # INSIDE the lock (race-free clobber-warn input): the old value line
        # if the key existed (empty line for empty string), nothing if absent.
        # Validate args BEFORE entering the lock so a bad invocation
        # doesn't briefly hold the lock for no reason.
        if verb == "set-bool" and rest[1] not in ("true", "false"):
            print("_toml: set-bool wants true|false", file=sys.stderr)
            return 2
        if verb == "set-int":
            try:
                _coerce("int", rest[0], rest[1])
            except ValueError as e:
                print(f"_toml: set-int: {e}", file=sys.stderr)
                return 2
        with _locked_rmw(file) as data:
            if verb == "unset":
                _unset_path(data, rest[0])
            else:
                key, raw = rest[0], rest[1]
                if verb == "set-bool":
                    _set_path(data, key, raw == "true")
                elif verb == "set-int":
                    _set_path(data, key, int(raw))  # pre-validated above
                else:
                    if print_old:
                        try:
                            prev = _walk(data, key)
                            if not isinstance(prev, dict):
                                print(prev if isinstance(prev, str) else _emit_value(prev))
                        except KeyError:
                            pass
                    _set_path(data, key, _parse_raw(raw))
        return 0

    if verb == "set-many-if":
        # #240: conditional-mirror transaction. Usage:
        #   set-many-if <file> <pred-key> <expected> --then <triplets> --also <triplets>
        # --also triplets are written unconditionally; --then triplets are
        # included iff <pred-key>'s CURRENT value == <expected>, evaluated
        # INSIDE the lock (an absent pred-key is a mismatch). This is the
        # primitive that makes "mirror top-level iff this issue is the active
        # one" race-free — a read-then-set-many pair has a TOCTOU window.
        # All triplets (both lists) validate before any write; exit 2 on any
        # validation/parse error with the file untouched (_NoWrite).
        # RESERVED: a triplet VALUE can never be the literal "--then"/"--also"
        # (it would switch buckets; the count/type validation then fails loud
        # — a write-DoS on those two values, never silent corruption).
        try:
            if len(rest) < 2:
                print("_toml: set-many-if wants <pred-key> <expected> --then ... --also ...", file=sys.stderr)
                return 2
            pred_key, expected = rest[0], rest[1]
            then_raw: list[str] = []
            also_raw: list[str] = []
            bucket = None
            for tok in rest[2:]:
                if tok == "--then":
                    bucket = then_raw
                elif tok == "--also":
                    bucket = also_raw
                elif bucket is None:
                    print(f"_toml: set-many-if: unexpected '{tok}' before --then/--also", file=sys.stderr)
                    return 2
                else:
                    bucket.append(tok)

            def _triplets(raw: list[str], label: str):
                if len(raw) % 3 != 0:
                    raise ValueError(f"{label} wants <str|int|bool> <key> <value> triplets")
                out = []
                for i in range(0, len(raw), 3):
                    out.append((raw[i + 1], _coerce(raw[i], raw[i + 1], raw[i + 2])))
                return out

            try:
                then_triplets = _triplets(then_raw, "--then")
                also_triplets = _triplets(also_raw, "--also")
            except ValueError as e:
                print(f"_toml: set-many-if: {e}", file=sys.stderr)
                return 2
            with _locked_rmw(file) as data:
                try:
                    cur = _walk(data, pred_key)
                    cur_str = cur if isinstance(cur, str) else _emit_value(cur)
                    matched = (not isinstance(cur, dict)) and cur_str == expected
                except KeyError:
                    matched = False
                for key, value in also_triplets:
                    _set_path(data, key, value)
                if matched:
                    for key, value in then_triplets:
                        _set_path(data, key, value)
            return 0
        except tomllib.TOMLDecodeError as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2

    if verb in {"set-many", "set-if"}:
        # #96 transactional verbs. Both catch parse errors as exit 2 (the #99
        # convention `get` already follows) and escape the RMW without a dump
        # on any rejection path (see _NoWrite).
        try:
            if verb == "set-many":
                # Triplets: <str|int|bool> <key> <value> ... Validate ALL
                # before any write (all-or-nothing).
                if not rest or len(rest) % 3 != 0:
                    print("_toml: set-many wants <str|int|bool> <key> <value> triplets", file=sys.stderr)
                    return 2
                triplets = []
                for i in range(0, len(rest), 3):
                    typ, key, raw = rest[i], rest[i + 1], rest[i + 2]
                    try:
                        triplets.append((key, _coerce(typ, key, raw)))
                    except ValueError as e:
                        print(f"_toml: set-many: {e}", file=sys.stderr)
                        return 2
                with _locked_rmw(file) as data:
                    if sm_print_old is not None:
                        try:
                            prev = _walk(data, sm_print_old)
                            if not isinstance(prev, dict):
                                print(prev if isinstance(prev, str) else _emit_value(prev))
                        except KeyError:
                            pass
                    for key, value in triplets:
                        _set_path(data, key, value)
                return 0
            # set-if <file> <key> <expected|--absent> <new>
            if len(rest) != 3:
                print("_toml: set-if wants <key> <expected|--absent> <new>", file=sys.stderr)
                return 2
            key, expected, new_raw = rest
            with _locked_rmw(file) as data:
                try:
                    cur = _walk(data, key)
                    if isinstance(cur, dict):
                        # A table is not CAS-able (review L1: keep the exit
                        # contract — 0/2/3 — instead of a traceback).
                        raise _NoWrite(2, "")
                    cur_str = cur if isinstance(cur, str) else _emit_value(cur)
                    absent = False
                except KeyError:
                    cur_str, absent = None, True
                ok = absent if expected == "--absent" else ((not absent) and cur_str == expected)
                if not ok:
                    raise _NoWrite(3, "" if absent else cur_str)
                _set_path(data, key, _parse_raw(new_raw))
            return 0
        except _NoWrite as nw:
            if nw.msg:
                print(nw.msg)
            return nw.code
        except tomllib.TOMLDecodeError as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2

    if verb == "transact":
        # #327: ONE locked transaction composing the context choreography's
        # moves in FIXED order — snapshot (top-level → table, replace-stale),
        # restore (table → top-level with typed defaults), set (plain typed
        # triplets), unset (idempotent deletes) — plus --print-old <key>
        # emitting the pre-write value in-lock (the #96 clobber-warn input).
        # Replaces the save/clear/restore/displacement multi-transaction
        # choreography whose crash/interleave windows were the #98/#316/#317
        # bug class: with one _locked_rmw + atomic replace, a reader or crash
        # sees whole-old or whole-new, never a mix. Validation is
        # all-or-nothing before the lock (exit 2, file untouched).
        # RESERVED: a value can never be a literal group token (--print-old/
        # --snapshot/--restore/--set/--unset) — it would switch buckets and
        # the count/type validation then fails loud (exit 2), never silent
        # corruption (set-many-if's #240 reservation, same class; values on
        # this path are machine-controlled state keys/defaults).
        try:
            groups: dict[str, list[str]] = {
                "--print-old": [], "--snapshot": [], "--restore": [],
                "--set": [], "--unset": [],
            }
            seen: set[str] = set()
            bucket = None
            for tok in rest:
                if tok in groups:
                    # A repeated group flag silently appending to the first
                    # occurrence would mis-parent its args (review NIT) —
                    # reject loudly instead.
                    if tok in seen:
                        print(f"_toml: transact: duplicate group flag '{tok}'", file=sys.stderr)
                        return 2
                    seen.add(tok)
                    bucket = groups[tok]
                elif bucket is None:
                    print(f"_toml: transact: unexpected '{tok}' before a group flag", file=sys.stderr)
                    return 2
                else:
                    bucket.append(tok)
            if not (groups["--snapshot"] or groups["--restore"] or groups["--set"] or groups["--unset"]):
                print("_toml: transact wants at least one of --snapshot/--restore/--set/--unset", file=sys.stderr)
                return 2
            print_old = None
            if "--print-old" in seen:
                # Flag-seen check (review NIT): an EMPTY --print-old group
                # would otherwise be silently ignored and disable a caller's
                # clobber-warn without a trace.
                if len(groups["--print-old"]) != 1:
                    print("_toml: transact: --print-old wants exactly one key", file=sys.stderr)
                    return 2
                print_old = groups["--print-old"][0]
            snap = groups["--snapshot"]
            if snap and len(snap) < 2:
                print("_toml: transact: --snapshot wants <table> <key>...", file=sys.stderr)
                return 2
            snap_table, snap_keys = (snap[0], snap[1:]) if snap else (None, [])
            res = groups["--restore"]
            restore_table = None
            restore_specs: list[tuple[str, str, object]] = []
            if res:
                if len(res) < 4 or (len(res) - 1) % 3 != 0:
                    print("_toml: transact: --restore wants <table> then <str|int|bool> <key> <default> triplets", file=sys.stderr)
                    return 2
                restore_table = res[0]
                for i in range(1, len(res), 3):
                    typ, key, dflt = res[i], res[i + 1], res[i + 2]
                    restore_specs.append((typ, key, _coerce(typ, key, dflt)))
            set_triplets = []
            sraw = groups["--set"]
            if sraw:
                if len(sraw) % 3 != 0:
                    print("_toml: transact: --set wants <str|int|bool> <key> <value> triplets", file=sys.stderr)
                    return 2
                for i in range(0, len(sraw), 3):
                    set_triplets.append((sraw[i + 1], _coerce(sraw[i], sraw[i + 1], sraw[i + 2])))
            with _locked_rmw(file) as data:
                if print_old is not None:
                    try:
                        prev = _walk(data, print_old)
                        if not isinstance(prev, dict):
                            print(prev if isinstance(prev, str) else _emit_value(prev))
                    except KeyError:
                        pass
                if snap_table is not None:
                    # Replace-stale + in-lock gather: the crash-after-unset
                    # hazard and the torn lock-free gather are both gone.
                    _unset_path(data, snap_table)
                    for k in snap_keys:
                        v = data.get(k)
                        if isinstance(v, dict) or v is None or v == "":
                            continue          # skip absent/empty (the old [[ -n ]])
                        _set_path(data, f"{snap_table}.{k}", v)
                if restore_table is not None:
                    for typ, key, dflt in restore_specs:
                        try:
                            raw = _walk(data, f"{restore_table}.{key}")
                        except KeyError:
                            raw = None
                        if isinstance(raw, dict):
                            raw = None
                        val = dflt
                        if raw is not None:
                            if typ == "int":
                                # legacy snapshots stored ints as digit STRINGS
                                if isinstance(raw, bool):
                                    pass
                                elif isinstance(raw, int):
                                    val = raw
                                elif isinstance(raw, str) and raw.isdigit():
                                    val = int(raw)
                            elif typ == "bool":
                                if isinstance(raw, bool):
                                    val = raw
                                elif raw in ("true", "false"):
                                    val = raw == "true"
                            else:
                                val = raw if isinstance(raw, str) else _emit_value(raw)
                        _set_path(data, key, val)
                for key, value in set_triplets:
                    _set_path(data, key, value)
                for k in groups["--unset"]:
                    _unset_path(data, k)
            return 0
        except ValueError as e:
            print(f"_toml: transact: {e}", file=sys.stderr)
            return 2
        except tomllib.TOMLDecodeError as e:
            print(f"_toml: {file}: {e}", file=sys.stderr)
            return 2

    print(f"_toml: unknown verb '{verb}'", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
